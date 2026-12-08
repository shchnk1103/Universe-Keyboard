import Foundation
import XCTest

@testable import KeyboardCore

/// RIME-PERF-107 P1: closed deploy-stage timers (prepare/maintenance/smoke/publish).
final class DeployStageTimerDiagnosticsTests: XCTestCase {

    private static let processInstanceID = UUID(uuidString: "00000000-0000-0000-0000-00000000D107")!

    func testDeployStageEnumMapsOntoClosedDurationMetricsWithoutDrift() {
        XCTAssertEqual(DiagnosticEvent.DeployStage.prepare.durationMetric, .prepare)
        XCTAssertEqual(DiagnosticEvent.DeployStage.maintenance.durationMetric, .maintenance)
        XCTAssertEqual(DiagnosticEvent.DeployStage.smoke.durationMetric, .smoke)
        XCTAssertEqual(DiagnosticEvent.DeployStage.publish.durationMetric, .publish)
        XCTAssertEqual(
            Set(DiagnosticEvent.DeployStage.allCases.map(\.durationMetric)),
            DiagnosticEvent.deployStageDurationMetrics
        )
        XCTAssertEqual(DiagnosticEvent.DurationMetric.prepare.rawValue, "prepare_ms")
        XCTAssertEqual(DiagnosticEvent.DurationMetric.maintenance.rawValue, "maintenance_ms")
        XCTAssertEqual(DiagnosticEvent.DurationMetric.smoke.rawValue, "smoke_ms")
        XCTAssertEqual(DiagnosticEvent.DurationMetric.publish.rawValue, "publish_ms")
    }

    func testV7DeployStageTimerEventRoundTripsThroughThePinnedWireValidator() throws {
        let event = try XCTUnwrap(makeDeployStageEvent())
        let data = try JSONEncoder().encode(event)
        XCTAssertNil(
            DiagnosticEventWireValidator.rejectionReason(for: data),
            "a v7 deploy-stage timer event must pass the pinned validator unchanged"
        )
        let decoded = try JSONDecoder().decode(DiagnosticEvent.self, from: data)
        XCTAssertEqual(decoded.code, .deployStageTimed)
        XCTAssertEqual(decoded.schemaVersion, 7)
        XCTAssertEqual(decoded.origin, .mainApp)
        XCTAssertEqual(decoded.fields, event.fields)
    }

    func testV7WireValidationAcceptsEveryDeployStageDurationName() throws {
        for stage in DiagnosticEvent.DeployStage.allCases {
            let event = try XCTUnwrap(
                DiagnosticEvent.makeV7DeployStageTimerEvent(
                    fields: [.duration(stage.durationMetric, 12)],
                    utcTimestamp: Date(timeIntervalSince1970: 1_765_000_100),
                    monotonicNanoseconds: 3,
                    origin: .mainApp,
                    processInstanceID: Self.processInstanceID,
                    localSequence: 1
                )
            )
            let data = try JSONEncoder().encode(event)
            XCTAssertNil(
                DiagnosticEventWireValidator.rejectionReason(for: data),
                "\(stage.durationMetric.rawValue) must pass the v7 validator"
            )
        }
    }

    func testUnknownDurationNameIsRejected() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(makeDeployStageEvent()))
                as? [String: Any]
        )
        var fields = try XCTUnwrap(object["fields"] as? [[String: Any]])
        fields[0]["name"] = "not_a_real_stage_ms"
        object["fields"] = fields
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        XCTAssertEqual(
            DiagnosticEventWireValidator.rejectionReason(for: data),
            .unknownValue
        )
    }

    func testOlderSchemaVersionsRejectDeployStageTimersAsIncomplete() throws {
        let data = try JSONEncoder().encode(try makeDeployStageEvent())
        XCTAssertNil(DiagnosticEventWireValidator.rejectionReason(for: data))
        for version in [3, 4, 5, 6] {
            let relabeled = try relabel(data, schemaVersion: version)
            let reason = DiagnosticEventWireValidator.rejectionReason(for: relabeled)
            XCTAssertTrue(
                reason == .unknownValue || reason == .unsupportedCode,
                "deploy-stage timers must be unknown/unsupported on schema v\(version), got \(String(describing: reason))"
            )
        }
    }

    func testFactoryRejectsExtensionOriginAndOutOfVocabularyFields() {
        XCTAssertNil(
            DiagnosticEvent.makeV7DeployStageTimerEvent(
                fields: [.duration(.prepare, 1)],
                utcTimestamp: Date(),
                monotonicNanoseconds: 1,
                origin: .keyboardExtension,
                processInstanceID: Self.processInstanceID,
                localSequence: 1
            )
        )
        XCTAssertNil(
            DiagnosticEvent.makeV7DeployStageTimerEvent(
                fields: [.duration(.firstKeyTotal, 1)],
                utcTimestamp: Date(),
                monotonicNanoseconds: 1,
                origin: .mainApp,
                processInstanceID: Self.processInstanceID,
                localSequence: 1
            )
        )
        XCTAssertNil(
            DiagnosticEvent.makeV7DeployStageTimerEvent(
                fields: [.duration(.prepare, -1)],
                utcTimestamp: Date(),
                monotonicNanoseconds: 1,
                origin: .mainApp,
                processInstanceID: Self.processInstanceID,
                localSequence: 1
            )
        )
        XCTAssertNil(
            DiagnosticEvent.makeV7DeployStageTimerEvent(
                fields: [],
                utcTimestamp: Date(),
                monotonicNanoseconds: 1,
                origin: .mainApp,
                processInstanceID: Self.processInstanceID,
                localSequence: 1
            )
        )
    }

    func testStageTimerEmissionThroughPairedWriterMarksSnapshotComplete() async throws {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "rime-perf-107-deploy-stage-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let rootOwner = DiagnosticsJournalWriter(
            rootURL: rootURL,
            origin: .mainApp,
            processInstanceID: UUID(),
            isMainAppWriter: true
        )
        try await rootOwner.prepareRootIfOwnedByMainApp()

        let event = try XCTUnwrap(makeDeployStageEvent())
        let writer = DiagnosticsJournalWriter(
            rootURL: rootURL,
            origin: .mainApp,
            processInstanceID: Self.processInstanceID,
            isMainAppWriter: true,
            writerVersion: .pairedBuild
        )
        try await writer.append([event])

        let snapshot = try await DiagnosticsJournalReader(rootURL: rootURL).latest()
        XCTAssertTrue(snapshot.completeness.isComplete)
        XCTAssertEqual(snapshot.events.map(\.code), [.deployStageTimed])
        XCTAssertEqual(
            snapshot.events.first?.fields.compactMap { field -> String? in
                if case let .duration(name, _) = field { return name.rawValue }
                return nil
            }.sorted(),
            ["maintenance_ms", "prepare_ms", "publish_ms", "smoke_ms"]
        )
    }

    private func makeDeployStageEvent() throws -> DiagnosticEvent {
        try XCTUnwrap(
            DiagnosticEvent.makeV7DeployStageTimerEvent(
                fields: [
                    .duration(.prepare, 120),
                    .duration(.maintenance, 3400),
                    .duration(.smoke, 210),
                    .duration(.publish, 880),
                ],
                utcTimestamp: Date(timeIntervalSince1970: 1_765_000_100),
                monotonicNanoseconds: 9,
                origin: .mainApp,
                processInstanceID: Self.processInstanceID,
                localSequence: 1
            )
        )
    }

    private func relabel(_ data: Data, schemaVersion: Int) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["schemaVersion"] = schemaVersion
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
