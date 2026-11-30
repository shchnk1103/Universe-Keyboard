import Foundation
import XCTest

@testable import KeyboardCore

/// REL-105-D3A（G-A1/G-A2）：内容无关 schema 切换锚点协议（ADR 0027）
/// 及其在 v1 journal 管道中的可见性。
final class SchemaSwitchDiagnosticTests: XCTestCase {
    // MARK: - Payload 有效性（closed 枚举配对规则）

    func testSkippedAnchorRequiresSkipReasonAndForbidsFailure() {
        XCTAssertFalse(
            DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(), stage: .deploymentTrigger, outcome: .skipped
            ).isValid
        )
        XCTAssertTrue(
            DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(), stage: .deploymentTrigger, outcome: .skipped,
                skipReason: .deploymentInFlight
            ).isValid
        )
        XCTAssertFalse(
            DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(), stage: .deploymentTrigger, outcome: .skipped,
                skipReason: .deploymentInFlight, failure: .noSelectableSchema
            ).isValid
        )
    }

    func testFailedAnchorRequiresFailure() {
        XCTAssertFalse(
            DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(), stage: .materialize, outcome: .failed,
                requestedSchema: .doublePinyinFlypy
            ).isValid
        )
        XCTAssertTrue(
            DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(), stage: .materialize, outcome: .failed,
                requestedSchema: .doublePinyinFlypy, failure: .materializeWriteFailed
            ).isValid
        )
    }

    func testDegradedAnchorRequiresRepresentableRequestedAndDifferentRealized() {
        XCTAssertFalse(
            DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(), stage: .startupSelection, outcome: .degraded,
                requestedSchema: .doublePinyinFlypy, realizedSchema: .doublePinyinFlypy
            ).isValid
        )
        XCTAssertTrue(
            DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(), stage: .startupSelection, outcome: .degraded,
                requestedSchema: .doublePinyinFlypy, realizedSchema: .lunaPinyin
            ).isValid
        )
        XCTAssertFalse(
            DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(), stage: .startupSelection, outcome: .degraded,
                realizedSchema: .lunaPinyin
            ).isValid
        )
    }

    func testMaterializeAnchorRequiresRequestedSchema() {
        XCTAssertFalse(
            DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(), stage: .materialize, outcome: .succeeded
            ).isValid
        )
        XCTAssertTrue(
            DiagnosticEvent.SchemaSwitchAnchor(
                operationID: UUID(), stage: .materialize, outcome: .succeeded,
                requestedSchema: .doublePinyinZrm, hostSchema: .rimeIce
            ).isValid
        )
    }

    // MARK: - Closed schema 映射

    func testSchemaMappingRejectsUnknownIDs() {
        XCTAssertNil(DiagnosticEvent.SchemaSwitchSchema(schemaID: "totally_unknown"))
        XCTAssertEqual(
            DiagnosticEvent.SchemaSwitchSchema(schemaID: "double_pinyin_flypy"),
            .doublePinyinFlypy
        )
        XCTAssertEqual(
            DiagnosticEvent.SchemaSwitchSchema(schemaID: "wanxiang_t9i"),
            .wanxiangT9i
        )
    }

    // MARK: - Codable round-trip + wire validator

    private func makeValidAnchor() -> DiagnosticEvent.SchemaSwitchPayload {
        .anchor(
            .init(
                operationID: UUID(),
                stage: .startupSelection,
                outcome: .degraded,
                requestedSchema: .doublePinyinFlypy,
                realizedSchema: .lunaPinyin
            )
        )
    }

    private func makeEvent(payload: DiagnosticEvent.SchemaSwitchPayload) throws -> DiagnosticEvent {
        DiagnosticEvent(
            utcTimestamp: Date(),
            monotonicNanoseconds: 42,
            origin: .mainApp,
            processInstanceID: UUID(),
            localSequence: 1,
            code: payload.code,
            level: .warning,
            category: .config,
            schemaSwitchPayload: payload
        )
    }

    func testAnchorEventRoundTripsThroughCodableAndPassesWireValidator() throws {
        let payload = makeValidAnchor()
        XCTAssertEqual(payload.code, .schemaSwitchAnchored)
        let event = try makeEvent(payload: payload)

        let data = try JSONEncoder().encode(event)
        XCTAssertNil(DiagnosticEventWireValidator.rejectionReason(for: data))
        let decoded = try JSONDecoder().decode(DiagnosticEvent.self, from: data)
        XCTAssertEqual(decoded.schemaSwitchPayload, payload)
        XCTAssertEqual(decoded.code, .schemaSwitchAnchored)
    }

    func testWireValidatorRejectsUnknownSchemaValue() throws {
        let payload = makeValidAnchor()
        let data = try JSONEncoder().encode(try makeEvent(payload: payload))
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        var mutated = object
        var anchorPayload = try XCTUnwrap(mutated["schemaSwitchPayload"] as? [String: Any])
        var anchorEvent = try XCTUnwrap(anchorPayload["anchor"] as? [String: Any])
        var anchorFields = try XCTUnwrap(anchorEvent["_0"] as? [String: Any])
        anchorFields["requestedSchema"] = "double_pinyin_unknown"
        anchorEvent["_0"] = anchorFields
        anchorPayload["anchor"] = anchorEvent
        mutated["schemaSwitchPayload"] = anchorPayload
        let mutatedData = try JSONSerialization.data(withJSONObject: mutated)
        XCTAssertEqual(
            DiagnosticEventWireValidator.rejectionReason(for: mutatedData),
            .unknownValue
        )
    }

    func testWireValidatorRejectsCodePayloadMismatch() throws {
        let payload = makeValidAnchor()
        let data = try JSONEncoder().encode(try makeEvent(payload: payload))
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        var mutated = object
        mutated["code"] = DiagnosticEvent.Code.rimeSyncInvoked.rawValue
        let mutatedData = try JSONSerialization.data(withJSONObject: mutated)
        XCTAssertEqual(
            DiagnosticEventWireValidator.rejectionReason(for: mutatedData),
            .invalidPayloadPairing
        )
    }

    // MARK: - G-A1：锚点事件在 v1 journal 可见（诊断页唯一读取管道）

    func testSchemaSwitchAnchorIsVisibleInV1Journal() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-schema-anchor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let writer = DiagnosticsJournalWriter(
            rootURL: rootURL,
            origin: .mainApp,
            isMainAppWriter: true
        )
        try await writer.prepareRootIfOwnedByMainApp()
        let runtime = DiagnosticsJournalRuntime(
            origin: .mainApp,
            isMainAppWriter: true,
            rootURL: { rootURL },
            isCategoryEnabled: { _ in true },
            flushDelay: 5
        )

        let payload = DiagnosticEvent.SchemaSwitchPayload.anchor(
            .init(
                operationID: UUID(),
                stage: .deploymentTrigger,
                outcome: .skipped,
                requestedSchema: .doublePinyinFlypy,
                skipReason: .deploymentInFlight
            )
        )
        runtime.recordSchemaSwitch(payload, level: .warning, category: .deployment)
        runtime.requestFlush()

        let reader = DiagnosticsJournalReader(rootURL: rootURL)
        var snapshot: DiagnosticsJournalSnapshot?
        for _ in 0..<100 {
            let latest = try await reader.latest()
            if !latest.events.isEmpty {
                snapshot = latest
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let events = try XCTUnwrap(snapshot?.events, "schema-switch anchor never reached the journal")
        XCTAssertEqual(events.map(\.code), [.schemaSwitchAnchored])
        XCTAssertEqual(events.first?.level, .warning)
        XCTAssertEqual(events.first?.category, .deployment)
        XCTAssertEqual(events.first?.schemaSwitchPayload, payload)
    }
}
