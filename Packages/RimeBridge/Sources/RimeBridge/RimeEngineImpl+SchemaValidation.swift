import Foundation
import KeyboardCore

/// REL-105-D3A (G-A3): fail-closed style observable state for
/// "realized schema ≠ requested schema". The keyboard chrome and diagnostics
/// can read this state instead of cross-checking preferences against engine state.
public struct RealizedSchemaMismatch: Sendable, Equatable {
    public let requestedSchemaID: String
    /// Nil when nothing was selectable at all (fail-closed selection published).
    public let realizedSchemaID: String?

    /// Nil means "no mismatch": the engine realized exactly what was requested.
    public static func evaluate(
        requestedSchemaID: String,
        actualSchemaID: String?
    ) -> RealizedSchemaMismatch? {
        guard actualSchemaID != requestedSchemaID else { return nil }
        return RealizedSchemaMismatch(
            requestedSchemaID: requestedSchemaID,
            realizedSchemaID: actualSchemaID
        )
    }
}

struct RimeStartupSchemaSelectionResult: Equatable {
    let selectedSchemaID: String?
    let usedSchemaEnumeration: Bool
    let schemaEnumerationAvailable: Bool
}

enum RimeStartupSchemaSelector {
    /// Startup fallback candidate for the quick select path. Shuangpin letter
    /// bindings use durable host provenance so a failed select never re-attempts
    /// the binding itself. Fog T9, unbound, and non-shuangpin bindings keep
    /// their previous candidate.
    static func fallbackSchemaID(
        baseSchemaID: String,
        schemeBinding26: String?,
        effectiveSchemaID: String,
        hostProvenance: RimeShuangpinHostProvenance?
    ) -> String {
        let normalizedBase = baseSchemaID == "t9" ? "rime_ice" : baseSchemaID
        guard RimeShuangpinVariant.isDoublePinyinSchemaID(effectiveSchemaID) else {
            let candidate = schemeBinding26 ?? normalizedBase
            return candidate == "t9" ? "rime_ice" : candidate
        }
        return (hostProvenance ?? .lunaPinyin).fallbackSchemaID
    }

    static func select(
        requested: String,
        fallback: String,
        attempt: (String) -> Bool,
        availableSchemaIDs: () -> [String]
    ) -> RimeStartupSchemaSelectionResult {
        if attempt(requested) {
            return RimeStartupSchemaSelectionResult(
                selectedSchemaID: requested,
                usedSchemaEnumeration: false,
                schemaEnumerationAvailable: true
            )
        }

        if fallback != requested, attempt(fallback) {
            return RimeStartupSchemaSelectionResult(
                selectedSchemaID: fallback,
                usedSchemaEnumeration: false,
                schemaEnumerationAvailable: true
            )
        }

        let schemaIDs = parsedSchemaIDs(from: availableSchemaIDs().joined(separator: ", "))
        guard !schemaIDs.isEmpty else {
            return RimeStartupSchemaSelectionResult(
                selectedSchemaID: nil,
                usedSchemaEnumeration: false,
                schemaEnumerationAvailable: false
            )
        }

        for candidateID in schemaIDs where candidateID != requested && candidateID != fallback {
            guard attempt(candidateID) else { continue }
            return RimeStartupSchemaSelectionResult(
                selectedSchemaID: candidateID,
                usedSchemaEnumeration: true,
                schemaEnumerationAvailable: true
            )
        }

        return RimeStartupSchemaSelectionResult(
            selectedSchemaID: nil,
            usedSchemaEnumeration: true,
            schemaEnumerationAvailable: true
        )
    }

    /// Bridge placeholders are availability sentinels, not schema IDs. An empty
    /// parsed list likewise marks enumeration unavailable and must not attempt
    /// any candidate.
    static func parsedSchemaIDs(from availableSchemas: String) -> [String] {
        let placeholders: Set<String> = ["(未初始化)", "(获取失败)", "(空)"]
        return
            availableSchemas
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .compactMap { rawID in
                let schemaID = rawID.components(separatedBy: " — ").first ?? rawID
                return schemaID.isEmpty || placeholders.contains(schemaID) ? nil : schemaID
            }
    }

    /// Pure builder for the S1-6 startup-selection anchor (G-A1/G-A3). The
    /// realized-vs-requested comparison happens here, once, at the source.
    static func startupSelectionAnchor(
        requestedSchemaID: String,
        selectedSchemaID: String?
    ) -> (payload: DiagnosticEvent.SchemaSwitchPayload, level: KeyboardCore.Logger.Level) {
        let requestedSchema = DiagnosticEvent.SchemaSwitchSchema(schemaID: requestedSchemaID)
        let anchor: DiagnosticEvent.SchemaSwitchAnchor
        let level: KeyboardCore.Logger.Level
        switch selectedSchemaID {
        case .some(let selected) where selected == requestedSchemaID:
            anchor = DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(),
                stage: .startupSelection,
                outcome: .succeeded,
                requestedSchema: requestedSchema,
                realizedSchema: DiagnosticEvent.SchemaSwitchSchema(schemaID: selected)
            )
            level = .info
        case .some(let selected):
            // Unknown IDs stay outside the closed anchor vocabulary. A degraded
            // outcome requires both requested and realized to be representable;
            // when either is outside the closed enum, report `.succeeded` (a
            // schema was selected, not `.noSelectableSchema`) and omit the
            // unrepresentable ID rather than fabricating a failure.
            let realizedSchema = DiagnosticEvent.SchemaSwitchSchema(schemaID: selected)
            guard requestedSchema != nil, let realizedSchema else {
                anchor = DiagnosticEvent.SchemaSwitchAnchor(
                    operationID: UUID(),
                    stage: .startupSelection,
                    outcome: .succeeded,
                    requestedSchema: requestedSchema,
                    realizedSchema: realizedSchema
                )
                level = .warning
                break
            }
            anchor = DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(),
                stage: .startupSelection,
                outcome: .degraded,
                requestedSchema: requestedSchema,
                realizedSchema: realizedSchema
            )
            level = .warning
        case nil:
            anchor = DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(),
                stage: .startupSelection,
                outcome: .failed,
                requestedSchema: requestedSchema,
                failure: .noSelectableSchema
            )
            level = .error
        }
        return (DiagnosticEvent.SchemaSwitchPayload.anchor(anchor), level)
    }
}

extension RimeEngineImpl {
    /// Cold startup uses the quick path only; full candidate validation remains
    /// in deployment diagnostics and recovery.
    func selectSchemaForStartup(_ schemaID: String, fallback: String) -> String? {
        let result = RimeStartupSchemaSelector.select(
            requested: schemaID,
            fallback: fallback,
            attempt: selectSchemaIfAvailable,
            availableSchemaIDs: { [bridge] in
                RimeStartupSchemaSelector.parsedSchemaIDs(from: bridge.availableSchemas())
            }
        )

        guard let selectedSchemaID = result.selectedSchemaID else {
            Logger.shared.error("No selectable schema is available for startup.", category: .engine)
            return nil
        }

        if selectedSchemaID != schemaID {
            Logger.shared.warning(
                "Startup schema '\(schemaID)' could not be selected; using '\(selectedSchemaID)'"
                    + (result.usedSchemaEnumeration ? " after fallback enumeration" : ""),
                category: .engine
            )
        }
        return selectedSchemaID
    }

    private func selectSchemaIfAvailable(_ schemaID: String) -> Bool {
        bridge.selectSchema(schemaID) && bridge.currentSchemaID() == schemaID
    }

    /// Tests a loaded schema with "ni"; a loaded schema with no candidates is
    /// unusable for typing.
    func functionalTestCandidates() -> Int {
        _ = bridge.processKey(0x006E, modifiers: 0)
        let output = parseOutput(bridge.processKey(0x0069, modifiers: 0))
        bridge.clearComposition()
        return output.candidates.count
    }

    @discardableResult
    func selectAndVerifySchema(_ schemaID: String, fallback: String) -> String? {
        let requested = bridge.selectSchema(schemaID)
        let actual = bridge.currentSchemaID()
        guard actual == schemaID else {
            Logger.shared.warning(
                requested
                    ? "selectSchema('\(schemaID)') returned true but currentSchemaID is '\(actual)'"
                    : "selectSchema('\(schemaID)') returned false",
                category: .engine
            )
            return fallbackToWorkingSchema(from: schemaID, fallback: fallback)
        }

        let candidateCount = functionalTestCandidates()
        guard candidateCount > 0 else {
            Logger.shared.warning(
                "Schema '\(schemaID)' loaded but produces no candidates for 'ni'",
                category: .engine
            )
            return fallbackToWorkingSchema(from: schemaID, fallback: fallback)
        }

        Logger.shared.info(
            "Schema '\(schemaID)' functional: 'ni' produced \(candidateCount) candidates",
            category: .engine
        )
        return actual
    }

    func fallbackToWorkingSchema(from schemaID: String, fallback: String) -> String? {
        if fallback != schemaID, bridge.selectSchema(fallback), bridge.currentSchemaID() == fallback {
            let candidateCount = functionalTestCandidates()
            if candidateCount > 0 {
                Logger.shared.info(
                    "Fallback to '\(fallback)' functional (\(candidateCount) candidates)",
                    category: .engine
                )
                return fallback
            }
        }

        let schemaIDs = RimeStartupSchemaSelector.parsedSchemaIDs(from: bridge.availableSchemas())
        for candidateID in schemaIDs where candidateID != schemaID && candidateID != fallback {
            guard bridge.selectSchema(candidateID), functionalTestCandidates() > 0 else { continue }
            Logger.shared.info("Fallback to '\(candidateID)' functional", category: .engine)
            return bridge.currentSchemaID()
        }

        Logger.shared.error("All schema fallbacks failed. Engine will not produce candidates.", category: .engine)
        return nil
    }
}
