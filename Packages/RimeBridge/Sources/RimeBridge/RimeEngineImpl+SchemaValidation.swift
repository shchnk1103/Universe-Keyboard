import KeyboardCore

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
