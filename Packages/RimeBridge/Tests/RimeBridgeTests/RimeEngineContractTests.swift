import Foundation
import RimeBridgeObjC
import XCTest

import struct os.OSAllocatedUnfairLock

@testable import KeyboardCore
@testable import RimeBridge

final class RimeEngineContractTests: XCTestCase {
    func testSessionDiagnosticFailsClosedBeforeSessionCreation() {
        let manager = RimeSessionManager()

        XCTAssertEqual(manager.currentSessionIdentifier(), 0)
        XCTAssertFalse(manager.isCurrentSessionValid())
    }

    func testPrintableKeycodesUseASCIIValues() {
        XCTAssertEqual(RimeEngineImpl.keycode(for: "a"), 0x0061)
        XCTAssertEqual(RimeEngineImpl.keycode(for: "Z"), 0x005A)
        XCTAssertEqual(RimeEngineImpl.keycode(for: " "), 0x0020)
    }

    func testControlKeycodesMatchRimeKeysyms() {
        XCTAssertEqual(RimeEngineImpl.keycode(for: "BackSpace"), 0xFF08)
        XCTAssertEqual(RimeEngineImpl.keycode(for: "Delete"), 0xFF08)
        XCTAssertEqual(RimeEngineImpl.keycode(for: "Return"), 0xFF0D)
        XCTAssertEqual(RimeEngineImpl.keycode(for: "Enter"), 0xFF0D)
        XCTAssertEqual(RimeEngineImpl.keycode(for: "Tab"), 0xFF09)
        XCTAssertEqual(RimeEngineImpl.keycode(for: "Escape"), 0xFF1B)
    }

    func testSpaceActionAliasMatchesLiteralSpace() {
        XCTAssertEqual(RimeEngineImpl.keycode(for: "space"), RimeEngineImpl.keycode(for: " "))
    }

    func testEmptyAndMultiscalarInputDoNotEmitAKeycode() {
        XCTAssertEqual(RimeEngineImpl.keycode(for: ""), 0)
        XCTAssertEqual(RimeEngineImpl.keycode(for: "ni"), 0)
    }

    func testHealthyStartupSchemaSelectionDoesNotEnumerateSchemas() {
        var attempted: [String] = []
        var enumerationCount = 0

        let result = RimeStartupSchemaSelector.select(
            requested: "rime_ice",
            fallback: "luna_pinyin",
            attempt: { schemaID in
                attempted.append(schemaID)
                return schemaID == "rime_ice"
            },
            availableSchemaIDs: {
                enumerationCount += 1
                return ["rime_ice", "luna_pinyin"]
            }
        )

        XCTAssertEqual(result.selectedSchemaID, "rime_ice")
        XCTAssertFalse(result.usedSchemaEnumeration)
        XCTAssertEqual(attempted, ["rime_ice"])
        XCTAssertEqual(enumerationCount, 0)
    }

    func testStartupSchemaSelectionUsesConfiguredFallbackBeforeEnumeration() {
        var attempted: [String] = []
        var enumerationCount = 0

        let result = RimeStartupSchemaSelector.select(
            requested: "missing",
            fallback: "luna_pinyin",
            attempt: { schemaID in
                attempted.append(schemaID)
                return schemaID == "luna_pinyin"
            },
            availableSchemaIDs: {
                enumerationCount += 1
                return ["other"]
            }
        )

        XCTAssertEqual(result.selectedSchemaID, "luna_pinyin")
        XCTAssertFalse(result.usedSchemaEnumeration)
        XCTAssertEqual(attempted, ["missing", "luna_pinyin"])
        XCTAssertEqual(enumerationCount, 0)
    }

    func testStartupSchemaSelectionEnumeratesOnlyAfterRequestedAndFallbackFail() {
        var attempted: [String] = []
        var enumerationCount = 0

        let result = RimeStartupSchemaSelector.select(
            requested: "missing",
            fallback: "luna_pinyin",
            attempt: { schemaID in
                attempted.append(schemaID)
                return schemaID == "other"
            },
            availableSchemaIDs: {
                enumerationCount += 1
                return ["missing", "luna_pinyin", "other"]
            }
        )

        XCTAssertEqual(result.selectedSchemaID, "other")
        XCTAssertTrue(result.usedSchemaEnumeration)
        XCTAssertEqual(attempted, ["missing", "luna_pinyin", "other"])
        XCTAssertEqual(enumerationCount, 1)
    }

    func testOutputParserSeparatesRawInputFromDisplayPreedit() {
        let output = RimeEngineImpl.parseOutputDictionary([
            "rawInput": "nihap",
            "preedit": "ni h a p",
            "cursorPos": 8,
            "candidates": [["text": "你好安排", "comment": ""]],
            "pageNo": 2,
            "isLastPage": false,
            "highlightedIndex": 0,
        ])

        XCTAssertEqual(output.rawInput, "nihap")
        XCTAssertEqual(output.composition?.preeditText, "ni h a p")
        XCTAssertEqual(output.candidatePageNumber, 2)
        XCTAssertEqual(output.candidates.map(\.text), ["你好安排"])
        XCTAssertTrue(output.hasMorePages)
        // Missing selStart/selEnd must remain nil (backward compatible).
        XCTAssertNil(output.composition?.selectionStart)
        XCTAssertNil(output.composition?.selectionEnd)
    }

    /// Gate 5 Phase 0.5: parser must pass through librime sel_start/sel_end as
    /// optional read-only metadata without inventing defaults.
    func testOutputParserPassesThroughEngineNativeSelectionRange() {
        let withRange = RimeEngineImpl.parseOutputDictionary([
            "rawInput": "qingweifan",
            "preedit": "qing wei fan",
            "cursorPos": 12,
            "selStart": 0,
            "selEnd": 4,
            "candidates": [["text": "请", "comment": "qing"]],
        ])
        XCTAssertEqual(withRange.composition?.selectionStart, 0)
        XCTAssertEqual(withRange.composition?.selectionEnd, 4)

        let missing = RimeEngineImpl.parseOutputDictionary([
            "rawInput": "ni",
            "preedit": "ni",
            "cursorPos": 2,
        ])
        XCTAssertNil(missing.composition?.selectionStart)
        XCTAssertNil(missing.composition?.selectionEnd)

        let objcNumbers = RimeEngineImpl.parseOutputDictionary([
            "rawInput": "ni",
            "preedit": "ni",
            "cursorPos": NSNumber(value: 2),
            "selStart": NSNumber(value: 0),
            "selEnd": NSNumber(value: 2),
        ])
        XCTAssertEqual(objcNumbers.composition?.selectionStart, 0)
        XCTAssertEqual(objcNumbers.composition?.selectionEnd, 2)
    }

    /// Gate 5 Phase 0.6: caret / composition.length / commitPreviewLen optional passthrough.
    func testOutputParserPassesThroughPhase06EngineNativeObservationFields() {
        let full = RimeEngineImpl.parseOutputDictionary([
            "rawInput": "qing'wei",
            "preedit": "qing wei",
            "cursorPos": 8,
            "selStart": 0,
            "selEnd": 8,
            "compositionLength": 8,
            "caretPos": 8,
            "commitPreviewLen": 3,
        ])
        XCTAssertEqual(full.composition?.length, 8)
        XCTAssertEqual(full.caretPositionInRaw, 8)
        XCTAssertEqual(full.commitPreviewLength, 3)

        let missing = RimeEngineImpl.parseOutputDictionary([
            "rawInput": "ni",
            "preedit": "ni",
            "cursorPos": 2,
        ])
        XCTAssertNil(missing.composition?.length)
        XCTAssertNil(missing.caretPositionInRaw)
        XCTAssertNil(missing.commitPreviewLength)
    }

    func testOutputParserAcceptsObjectiveCCollections() {
        let candidate = NSMutableDictionary()
        candidate["text"] = "你" as NSString
        candidate["comment"] = "" as NSString
        candidate["globalIndex"] = NSNumber(value: 0)

        let output = RimeEngineImpl.parseOutputDictionary([
            "rawInput": "ni",
            "preedit": "ni",
            "cursorPos": 2,
            "candidates": NSMutableArray(object: candidate),
            "isLastPage": true,
        ])

        XCTAssertEqual(output.candidates.map(\.text), ["你"])
        XCTAssertEqual(output.candidates.map(\.globalIndex), [0])
    }

    func testOutputParserUsesPhaseOneDefaultsWhenMetadataIsMissing() {
        let output = RimeEngineImpl.parseOutputDictionary([:])

        XCTAssertNil(output.rawInput)
        XCTAssertEqual(output.candidatePageNumber, 0)
    }

    func testFirstKeyBridgeTimingRequiresAllContentFreeTimingFields() {
        let timing = RimeFirstKeyBridgeTiming(rawOutput: [
            "firstProcessKeyLibrimeDurationMs": NSNumber(value: 12.5),
            "firstProcessKeyOutputDurationMs": NSNumber(value: 3.25),
            "firstProcessKeyTotalDurationMs": NSNumber(value: 15.75),
        ])

        XCTAssertEqual(timing?.librimeProcessKeyMs, 12.5)
        XCTAssertEqual(timing?.outputCollectionMs, 3.25)
        XCTAssertEqual(timing?.totalMs, 15.75)
        XCTAssertNil(
            RimeFirstKeyBridgeTiming(rawOutput: [
                "firstProcessKeyLibrimeDurationMs": NSNumber(value: 12.5)
            ]))
    }

    func testCandidateWindowParserPreservesGlobalIndexes() {
        let window = RimeEngineImpl.parseCandidateWindowDictionary([
            "startIndex": 9,
            "nextIndex": 12,
            "hasMoreCandidates": true,
            "candidates": [
                ["text": "今", "comment": "", "globalIndex": 9],
                ["text": "金", "comment": "", "globalIndex": 10],
                ["text": "仅", "comment": "", "globalIndex": 11],
            ],
        ])

        XCTAssertEqual(window.startIndex, 9)
        XCTAssertEqual(window.nextIndex, 12)
        XCTAssertTrue(window.hasMoreCandidates)
        XCTAssertEqual(window.candidates.map(\.text), ["今", "金", "仅"])
        XCTAssertEqual(window.candidates.map(\.globalIndex), [9, 10, 11])
    }

    func testDeploymentRequestCarriesFullCheckBoundary() {
        let request = RimeDeploymentRequest(
            mode: .fullCheck,
            sharedDataURL: URL(fileURLWithPath: "/shared"),
            userDataURL: URL(fileURLWithPath: "/user")
        )

        guard case .fullCheck = request.mode else {
            return XCTFail("Main app deployments must use full-check mode.")
        }
        XCTAssertEqual(request.sharedDataURL.path, "/shared")
        XCTAssertEqual(request.userDataURL.path, "/user")
    }

    func testDeploymentModulesIncludeLuaWhenBridgeIsLuaCapable() {
        XCTAssertTrue(RimeBridgeCapabilities.luaModuleCompiledIn)
        XCTAssertTrue(RimeBridgeCapabilities.deploymentModules.contains("lua"))
    }

    func testDeploymentIdentityRejectsUnavailableBridgeSentinels() {
        let unavailableVersions: [String?] = [
            nil,
            "",
            " \n\t",
            "(no api)",
            "  (NO API) ",
            "(unknown)",
            " \t(UNKNOWN)\n",
        ]

        for version in unavailableVersions {
            XCTAssertNil(
                RimeDeploymentIdentity.normalizedVersion(from: version),
                "Unavailable identity must fail closed: \(version ?? "nil")"
            )
        }
        XCTAssertEqual(
            RimeDeploymentIdentity.normalizedVersion(from: "  1.8.1  "),
            "1.8.1"
        )
    }

    func testRuntimeRecoveryRequestPreservesSessionOwnedBoundary() {
        let request = RimeDeploymentRequest(
            mode: .runtimeRecovery,
            sharedDataURL: URL(fileURLWithPath: "/shared"),
            userDataURL: URL(fileURLWithPath: "/user")
        )

        guard case .runtimeRecovery = request.mode else {
            return XCTFail("Keyboard recovery must remain a session-owned operation.")
        }
    }

    func testDeploymentServiceRejectsRuntimeRecoveryWithoutDeploymentDirectories() async throws {
        let request = RimeDeploymentRequest(
            mode: .runtimeRecovery,
            sharedDataURL: URL(fileURLWithPath: "/does-not-exist/shared"),
            userDataURL: URL(fileURLWithPath: "/does-not-exist/user")
        )

        let result = try await RimeDeploymentService().deploy(request)

        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.diagnosticMessage.contains("keyboard session engine"))
    }

    func testDeploymentServiceFailsClosedWhenActiveSchemaSmokeFails() async throws {
        let fixture = try makeDeploymentInputFixture(schemaID: "wanxiang")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
        let service = RimeDeploymentService(
            deployOperation: { _, _ in
                RimeDeploymentService.MaintenanceResult(succeeded: true, librimeVersion: "test")
            },
            schemaSmokeOperation: { _, _, _ in
                RimeSchemaRuntimeSmokeProbe.Result(
                    selectedRequestedSchema: true,
                    compositionPresent: true,
                    rawInputMatched: true,
                    candidateCount: 0,
                    hasHanCandidate: false,
                    unexpectedCommit: false
                )
            },
            luaSmokeOperation: { _, _, _ in Self.passingLuaSmokeResult }
        )

        let result = try await service.deploy(
            RimeDeploymentRequest(
                mode: .fullCheck,
                sharedDataURL: fixture.sharedURL,
                userDataURL: fixture.userURL,
                runtimeSmokeSchemaID: "wanxiang"
            )
        )

        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(result.runtimeSmokePassed, false)
        XCTAssertNil(result.luaRuntimeSmokePassed)
    }

    func testDeploymentServiceFailsClosedWhenMaintenanceHasNoSuccessReceipt() async throws {
        let fixture = try makeDeploymentInputFixture(schemaID: "wanxiang")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
        let service = RimeDeploymentService(
            deployOperation: { _, _ in
                RimeDeploymentService.MaintenanceResult(succeeded: false, librimeVersion: "test")
            },
            schemaSmokeOperation: { _, _, _ in
                RimeSchemaRuntimeSmokeProbe.Result(
                    selectedRequestedSchema: true,
                    compositionPresent: true,
                    rawInputMatched: true,
                    candidateCount: 3,
                    hasHanCandidate: true,
                    unexpectedCommit: false
                )
            },
            luaSmokeOperation: { _, _, _ in Self.passingLuaSmokeResult }
        )

        let result = try await service.deploy(
            RimeDeploymentRequest(
                mode: .fullCheck,
                sharedDataURL: fixture.sharedURL,
                userDataURL: fixture.userURL,
                runtimeSmokeSchemaID: "wanxiang"
            )
        )

        XCTAssertFalse(result.succeeded)
        XCTAssertNil(result.runtimeSmokePassed)
    }

    func testDeploymentServiceFailsClosedWhenMaintenanceForwardsUnavailableIdentity() async throws {
        let fixture = try makeDeploymentInputFixture(schemaID: "wanxiang")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        for unavailableIdentity in ["(no api)", "(unknown)"] {
            let service = RimeDeploymentService(
                deployOperation: { _, _ in
                    RimeDeploymentService.MaintenanceResult(
                        succeeded: true,
                        librimeVersion: unavailableIdentity
                    )
                },
                schemaSmokeOperation: { _, _, _ in
                    RimeSchemaRuntimeSmokeProbe.Result(
                        selectedRequestedSchema: true,
                        compositionPresent: true,
                        rawInputMatched: true,
                        candidateCount: 3,
                        hasHanCandidate: true,
                        unexpectedCommit: false
                    )
                },
                luaSmokeOperation: { _, _, _ in Self.passingLuaSmokeResult }
            )

            let result = try await service.deploy(
                RimeDeploymentRequest(
                    mode: .fullCheck,
                    sharedDataURL: fixture.sharedURL,
                    userDataURL: fixture.userURL,
                    runtimeSmokeSchemaID: "wanxiang"
                )
            )

            XCTAssertFalse(result.succeeded, unavailableIdentity)
            XCTAssertNil(result.librimeVersion, unavailableIdentity)
        }
    }

    func testDeploymentServiceAcceptsTerminalDeployAndWorkingActiveSchema() async throws {
        let fixture = try makeDeploymentInputFixture(schemaID: "wanxiang")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
        let service = RimeDeploymentService(
            deployOperation: { _, _ in
                RimeDeploymentService.MaintenanceResult(succeeded: true, librimeVersion: "test")
            },
            schemaSmokeOperation: { _, _, schemaID in
                RimeSchemaRuntimeSmokeProbe.Result(
                    selectedRequestedSchema: schemaID == "wanxiang",
                    compositionPresent: true,
                    rawInputMatched: true,
                    candidateCount: 3,
                    hasHanCandidate: true,
                    unexpectedCommit: false
                )
            },
            luaSmokeOperation: { _, _, _ in Self.passingLuaSmokeResult }
        )

        let result = try await service.deploy(
            RimeDeploymentRequest(
                mode: .fullCheck,
                sharedDataURL: fixture.sharedURL,
                userDataURL: fixture.userURL,
                runtimeSmokeSchemaID: "wanxiang"
            )
        )

        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.runtimeSmokePassed, true)
        XCTAssertNil(result.luaRuntimeSmokePassed)
    }

    func testDeploymentServiceRejectsMissingActiveSchemaInCustomYamlBeforeMaintenance() async throws {
        let fixture = try makeDeploymentInputFixture(schemaID: "rime_ice")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
        let service = RimeDeploymentService(
            deployOperation: { _, _ in
                RimeDeploymentService.MaintenanceResult(succeeded: true, librimeVersion: "test")
            },
            schemaSmokeOperation: { _, _, _ in
                RimeSchemaRuntimeSmokeProbe.Result(
                    selectedRequestedSchema: true,
                    compositionPresent: true,
                    rawInputMatched: true,
                    candidateCount: 1,
                    hasHanCandidate: true,
                    unexpectedCommit: false
                )
            },
            luaSmokeOperation: { _, _, _ in Self.passingLuaSmokeResult }
        )

        let result = try await service.deploy(
            RimeDeploymentRequest(
                mode: .fullCheck,
                sharedDataURL: fixture.sharedURL,
                userDataURL: fixture.userURL,
                runtimeSmokeSchemaID: "wanxiang"
            )
        )

        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.diagnosticMessage.contains("deployment input is incomplete"))
    }

    func testDeploymentServiceObservesRealTerminalSuccessAndFunctionalSchema() async throws {
        let fixture = try makeFunctionalContractDeploymentFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let result = try await RimeDeploymentService().deploy(
            RimeDeploymentRequest(
                mode: .fullCheck,
                sharedDataURL: fixture.sharedURL,
                userDataURL: fixture.userURL,
                runtimeSmokeSchemaID: "contract_fixture"
            )
        )

        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.runtimeSmokePassed, true)
    }

    func testSchemaSmokeRejectsEchoCandidateWrongRawInputAndEarlierCommit() {
        let composing = RimeComposition(preeditText: "ni", cursorPosition: 2)
        let hanWindow = RimeCandidateWindow(
            candidates: [RimeCandidate(text: "你")],
            startIndex: 0,
            nextIndex: 1,
            hasMoreCandidates: false
        )
        let echoWindow = RimeCandidateWindow(
            candidates: [RimeCandidate(text: "ni")],
            startIndex: 0,
            nextIndex: 1,
            hasMoreCandidates: false
        )

        XCTAssertFalse(
            RimeSchemaRuntimeSmokeProbe.evaluate(
                outputs: [RimeOutput(rawInput: "ni", composition: composing)],
                window: echoWindow,
                selectedRequestedSchema: true
            ).passed
        )
        XCTAssertFalse(
            RimeSchemaRuntimeSmokeProbe.evaluate(
                outputs: [RimeOutput(rawInput: "n", composition: composing)],
                window: hanWindow,
                selectedRequestedSchema: true
            ).passed
        )
        XCTAssertFalse(
            RimeSchemaRuntimeSmokeProbe.evaluate(
                outputs: [
                    RimeOutput(committedText: "unexpected"),
                    RimeOutput(rawInput: "ni", composition: composing),
                ],
                window: hanWindow,
                selectedRequestedSchema: true
            ).passed
        )
        XCTAssertTrue(
            RimeSchemaRuntimeSmokeProbe.evaluate(
                outputs: [RimeOutput(rawInput: "ni", composition: composing)],
                window: hanWindow,
                selectedRequestedSchema: true
            ).passed
        )
        XCTAssertFalse(
            RimeSchemaRuntimeSmokeProbe.Result(
                selectedRequestedSchema: true,
                compositionPresent: true,
                rawInputMatched: true,
                candidateCount: 1,
                hasHanCandidate: true,
                unexpectedCommit: false,
                builtinQualityPassed: false
            ).passed
        )
        XCTAssertTrue(
            RimeSchemaRuntimeSmokeProbe.Result(
                selectedRequestedSchema: true,
                compositionPresent: true,
                rawInputMatched: true,
                candidateCount: 1,
                hasHanCandidate: true,
                unexpectedCommit: false,
                builtinQualityPassed: nil
            ).passed
        )
    }

    func testDeploymentInputValidatorRejectsUnsafeIDAndUnrelatedSchemaList() throws {
        let fixture = try makeDeploymentInputFixture(schemaID: "wanxiang")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        XCTAssertTrue(
            RimeSchemaDeploymentInputValidator.isReady(
                sharedDataURL: fixture.sharedURL,
                userDataURL: fixture.userURL,
                schemaID: "wanxiang"
            )
        )
        for unsafeID in ["", "../wanxiang", "wanxiang/path", "."] {
            XCTAssertFalse(
                RimeSchemaDeploymentInputValidator.isReady(
                    sharedDataURL: fixture.sharedURL,
                    userDataURL: fixture.userURL,
                    schemaID: unsafeID
                )
            )
        }

        try "unrelated:\n  schema_list:\n    - schema: wanxiang\n".write(
            to: fixture.userURL.appendingPathComponent("default.custom.yaml"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertFalse(
            RimeSchemaDeploymentInputValidator.isReady(
                sharedDataURL: fixture.sharedURL,
                userDataURL: fixture.userURL,
                schemaID: "wanxiang"
            )
        )
    }

    func testDeploymentInputValidatorRejectsMissingEmptyAndDirectoryInputs() throws {
        for target in ["schema", "custom"] {
            for kind in ["missing", "empty", "directory"] {
                let fixture = try makeDeploymentInputFixture(schemaID: "wanxiang")
                defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
                let url =
                    target == "schema"
                    ? fixture.sharedURL.appendingPathComponent("wanxiang.schema.yaml")
                    : fixture.userURL.appendingPathComponent("default.custom.yaml")
                try FileManager.default.removeItem(at: url)
                if kind == "empty" {
                    try Data().write(to: url)
                } else if kind == "directory" {
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                }

                XCTAssertFalse(
                    RimeSchemaDeploymentInputValidator.isReady(
                        sharedDataURL: fixture.sharedURL,
                        userDataURL: fixture.userURL,
                        schemaID: "wanxiang"
                    ),
                    "\(target) \(kind) must fail closed"
                )
            }
        }
    }

    // MARK: - S1-4 deploy gate reason lines (PB-LOG-D3-BLINDSPOT-IMPL-001)

    private func makeGateService() -> RimeDeploymentService {
        RimeDeploymentService(
            deployOperation: { _, _ in
                RimeDeploymentService.MaintenanceResult(succeeded: true, librimeVersion: "test")
            },
            schemaSmokeOperation: { _, _, _ in
                // Passing smoke shape (candidateCount > 0 && hasHanCandidate):
                // this suite isolates the deploy-input gate, not smoke semantics.
                RimeSchemaRuntimeSmokeProbe.Result(
                    selectedRequestedSchema: true,
                    compositionPresent: true,
                    rawInputMatched: true,
                    candidateCount: 1,
                    hasHanCandidate: true,
                    unexpectedCommit: false
                )
            },
            luaSmokeOperation: { _, _, _ in Self.passingLuaSmokeResult }
        )
    }

    private func deployWithCapturedLogger(
        fixture: (rootURL: URL, sharedURL: URL, userURL: URL)
    ) async throws -> (succeeded: Bool, diagnosticMessage: String, gateLines: [String]) {
        try await withCapturedLogger { capture in
            let result = try await self.makeGateService().deploy(
                RimeDeploymentRequest(
                    mode: .fullCheck,
                    sharedDataURL: fixture.sharedURL,
                    userDataURL: fixture.userURL,
                    runtimeSmokeSchemaID: "wanxiang"
                )
            )
            let lines = await capture.snapshotForTesting().persistedLines
            return (
                result.succeeded,
                result.diagnosticMessage,
                lines.filter { $0.contains("SCHEMA deploy_gate") }
            )
        }
    }

    func testDeployGateStaysSilentOnHealthyInputs() async throws {
        let fixture = try makeDeploymentInputFixture(schemaID: "wanxiang")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let (succeeded, _, gateLines) = try await deployWithCapturedLogger(fixture: fixture)
        XCTAssertTrue(succeeded)
        XCTAssertEqual(gateLines, [], String(describing: gateLines))
    }

    func testDeployGateEmitsMissingSchemaYamlReason() async throws {
        let fixture = try makeDeploymentInputFixture(schemaID: "wanxiang")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
        try FileManager.default.removeItem(
            at: fixture.sharedURL.appendingPathComponent("wanxiang.schema.yaml"))

        let (succeeded, diagnostic, gateLines) = try await deployWithCapturedLogger(fixture: fixture)
        XCTAssertFalse(succeeded)
        XCTAssertTrue(diagnostic.contains("deployment input is incomplete"), diagnostic)
        XCTAssertEqual(
            gateLines.map { $0.hasSuffix("SCHEMA deploy_gate reason=missing_schema_yaml") },
            [true],
            String(describing: gateLines)
        )
        XCTAssertTrue(gateLines[0].contains("[WARN] [DEPLOY] "), gateLines[0])
    }

    func testDeployGateEmitsEmptyCustomYamlReason() async throws {
        let fixture = try makeDeploymentInputFixture(schemaID: "wanxiang")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
        try Data().write(
            to: fixture.userURL.appendingPathComponent("default.custom.yaml"))

        let (_, _, gateLines) = try await deployWithCapturedLogger(fixture: fixture)
        XCTAssertEqual(
            gateLines.map { $0.hasSuffix("SCHEMA deploy_gate reason=empty_custom_yaml") },
            [true],
            String(describing: gateLines)
        )
    }

    func testDeployGateEmitsAbsentInSchemaListReason() async throws {
        let fixture = try makeDeploymentInputFixture(schemaID: "wanxiang")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
        try "unrelated:\n  schema_list:\n    - schema: wanxiang\n".write(
            to: fixture.userURL.appendingPathComponent("default.custom.yaml"),
            atomically: true,
            encoding: .utf8
        )

        let (_, _, gateLines) = try await deployWithCapturedLogger(fixture: fixture)
        XCTAssertEqual(
            gateLines.map { $0.hasSuffix("SCHEMA deploy_gate reason=absent_in_schema_list") },
            [true],
            String(describing: gateLines)
        )
    }

    func testDeployGateEmitsMissingT2sDataReasonWhenOpenccAbsent() async throws {
        let fixture = try makeDeploymentInputFixture(schemaID: "wanxiang")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
        try FileManager.default.removeItem(
            at: fixture.sharedURL.appendingPathComponent("opencc", isDirectory: true))

        let (_, _, gateLines) = try await deployWithCapturedLogger(fixture: fixture)
        XCTAssertEqual(
            gateLines.map { $0.hasSuffix("SCHEMA deploy_gate reason=missing_t2s_data") },
            [true],
            String(describing: gateLines)
        )
    }

    func testRealDeployerFailsClosedForMalformedSchema() throws {
        let fixture = try makeFunctionalContractDeploymentFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
        try "schema: [\n".write(
            to: fixture.sharedURL.appendingPathComponent("contract_fixture.schema.yaml"),
            atomically: true,
            encoding: .utf8
        )

        XCTAssertFalse(
            RimeDeployer().deploy(
                withSharedDataDir: fixture.sharedURL.path,
                userDataDir: fixture.userURL.path
            )
        )
    }

    private func makeDeploymentInputFixture(
        schemaID: String
    ) throws -> (rootURL: URL, sharedURL: URL, userURL: URL) {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rime-deployment-input-\(UUID().uuidString)")
        let sharedURL = rootURL.appendingPathComponent("shared")
        let userURL = rootURL.appendingPathComponent("user")
        try FileManager.default.createDirectory(at: sharedURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userURL, withIntermediateDirectories: true)
        try "schema:\n  schema_id: \(schemaID)\n".write(
            to: sharedURL.appendingPathComponent("\(schemaID).schema.yaml"),
            atomically: true,
            encoding: .utf8
        )
        try "patch:\n  schema_list:\n    - schema: \(schemaID)\n".write(
            to: userURL.appendingPathComponent("default.custom.yaml"),
            atomically: true,
            encoding: .utf8
        )
        // S1-4 healthy baseline (PB-LOG-D3-BLINDSPOT-IMPL-001): real runtimes ship the
        // opencc conversion data next to the schemas; the deploy-gate t2s sub-check
        // treats its absence as `missing_t2s_data`.
        try FileManager.default.createDirectory(
            at: sharedURL.appendingPathComponent("opencc", isDirectory: true),
            withIntermediateDirectories: true
        )
        for name in ["opencc/t2s.json", "opencc/TSCharacters.ocd2", "opencc/TSPhrases.ocd2"] {
            try Data("fixture-opencc-data".utf8).write(
                to: sharedURL.appendingPathComponent(name)
            )
        }
        return (rootURL, sharedURL, userURL)
    }

    private func makeFunctionalContractDeploymentFixture() throws -> (
        rootURL: URL, sharedURL: URL, userURL: URL
    ) {
        let fixture = try makeDeploymentInputFixture(schemaID: "contract_fixture")
        let schema = """
            schema:
              schema_id: contract_fixture
              name: Deployment Contract Fixture
            engine:
              processors:
                - speller
                - selector
                - navigator
                - express_editor
              segmentors:
                - abc_segmentor
                - fallback_segmentor
              translators:
                - script_translator
            speller:
              alphabet: zyxwvutsrqponmlkjihgfedcba
            translator:
              dictionary: contract_fixture
            """
        try RimeConfigTemplates.generateDefaultYaml(
            activeSchemaID: "contract_fixture",
            rimeIceInstalled: false,
            pageSize: 9
        ).write(
            to: fixture.sharedURL.appendingPathComponent("default.yaml"),
            atomically: true,
            encoding: .utf8
        )
        try schema.write(
            to: fixture.sharedURL.appendingPathComponent("contract_fixture.schema.yaml"),
            atomically: true,
            encoding: .utf8
        )
        try RimeConfigTemplates.fallbackDict.replacingOccurrences(
            of: "name: luna_pinyin",
            with: "name: contract_fixture"
        ).write(
            to: fixture.sharedURL.appendingPathComponent("contract_fixture.dict.yaml"),
            atomically: true,
            encoding: .utf8
        )
        try RimeConfigTemplates.installationYaml.write(
            to: fixture.sharedURL.appendingPathComponent("installation.yaml"),
            atomically: true,
            encoding: .utf8
        )
        return fixture
    }

    private static let passingLuaSmokeResult = RimeLuaRuntimeSmokeProbe.Result(
        selectedRequestedSchema: true,
        luaModuleRegistered: true,
        caseResults: []
    )

    func testStandardSyncInstallationKeepsUnrelatedConfiguration() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rime-standard-sync-\(UUID().uuidString)", isDirectory: true)
        let userDataURL = root.appendingPathComponent("user", isDirectory: true)
        let syncURL = root.appendingPathComponent("sync", isDirectory: true)
        try FileManager.default.createDirectory(at: userDataURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let installationURL = userDataURL.appendingPathComponent("installation.yaml")
        try "distribution_name: Existing Rime\ninstallation_id: old-device\ncustom_flag: true\n".write(
            to: installationURL,
            atomically: true,
            encoding: .utf8
        )

        try RimeStandardSyncInstallation.configure(
            userDataURL: userDataURL,
            syncDirectoryURL: syncURL,
            installationID: "universe-ios-device"
        )

        let output = try String(contentsOf: installationURL, encoding: .utf8)
        XCTAssertTrue(output.contains("distribution_name: Existing Rime"))
        XCTAssertTrue(output.contains("custom_flag: true"))
        XCTAssertTrue(output.contains("installation_id: 'universe-ios-device'"))
        XCTAssertTrue(output.contains("sync_dir: '\(syncURL.path)'"))
        XCTAssertFalse(output.contains("installation_id: old-device"))
    }

    func testStandardSyncInstallationRejectsComplexManagedField() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rime-standard-sync-invalid-\(UUID().uuidString)", isDirectory: true)
        let userDataURL = root.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: userDataURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try "sync_dir: |\n  /unsafe\n".write(
            to: userDataURL.appendingPathComponent("installation.yaml"),
            atomically: true,
            encoding: .utf8
        )

        XCTAssertThrowsError(
            try RimeStandardSyncInstallation.configure(
                userDataURL: userDataURL,
                syncDirectoryURL: root.appendingPathComponent("sync", isDirectory: true),
                installationID: "universe-ios-device"
            )
        ) { error in
            XCTAssertEqual(error as? RimeStandardSyncError, .invalidInstallationConfiguration)
        }
    }

    func testStandardSyncServiceCreatesOfficialDeviceDirectory() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rime-standard-sync-service-\(UUID().uuidString)", isDirectory: true)
        let sharedDataURL = root.appendingPathComponent("shared", isDirectory: true)
        let userDataURL = root.appendingPathComponent("user", isDirectory: true)
        let syncDirectoryURL = root.appendingPathComponent("sync", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedDataURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userDataURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // librime 维护器要求共享目录至少含有基础 default.yaml；无需为这个
        // 资料同步测试构造完整 schema 或创建运行中的 userdb。
        try "config_version: '0.1'\nschema_list: []\n".write(
            to: sharedDataURL.appendingPathComponent("default.yaml"),
            atomically: true,
            encoding: .utf8
        )

        try await RimeStandardSyncService().synchronize(
            RimeStandardSyncRequest(
                sharedDataURL: sharedDataURL,
                userDataURL: userDataURL,
                syncDirectoryURL: syncDirectoryURL,
                installationID: "universe-ios-integration"
            )
        )

        let deviceDirectory = syncDirectoryURL.appendingPathComponent(
            "universe-ios-integration",
            isDirectory: true
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: deviceDirectory.path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: deviceDirectory.appendingPathComponent("installation.yaml").path
            ))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: userDataURL.appendingPathComponent("luna_pinyin.userdb").path
            ))
    }
}

// MARK: - Frozen seam harness (PB-LOG-D3-BLINDSPOT-IMPL-001)

/// In-memory capture logger installed via the frozen test seam. Its persistence
/// closures never touch the App Group `rime_diag_log` store.
private func makeCaptureLogger() -> Logger {
    let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
    return Logger(
        configuration: LoggerWriterConfiguration(
            persistence: LoggerPersistence(
                isCategoryEnabled: { _ in true },
                readLines: { lines.withLock { $0 } },
                persist: { updated, _ in lines.withLock { $0 = updated } },
                clear: { lines.withLock { $0 = [] } }
            )
        )
    )
}

/// Swaps `Logger.shared` for a capture logger for the duration of `body`.
/// Suites using the seam run serialized against the shared instance.
private func withCapturedLogger<T>(
    _ body: (Logger) async throws -> T
) async throws -> T {
    let capture = makeCaptureLogger()
    let original = Logger.shared
    Logger.replaceSharedForTesting(capture)
    defer { Logger.replaceSharedForTesting(original) }
    return try await body(capture)
}
