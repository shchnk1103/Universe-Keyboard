import Foundation
import KeyboardCore
import XCTest

@testable import Universe_Keyboard

/// RIME-PERF-107 P1: main-App diagnostics view must surface the four deploy-stage
/// duration names through the shared display formatter (deployment category).
final class DeployStageTimersAppSurfaceTests: XCTestCase {

    private static let processInstanceID = UUID(uuidString: "00000000-0000-0000-0000-00000000E107")!

    func testDeployStageTimerRecordReadsCompleteAndDisplaysEveryStage() async throws {
        let rootURL = try makeRoot()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let rootOwner = DiagnosticsJournalWriter(
            rootURL: rootURL,
            origin: .mainApp,
            processInstanceID: UUID(),
            isMainAppWriter: true
        )
        try await rootOwner.prepareRootIfOwnedByMainApp()

        let event = try XCTUnwrap(
            DiagnosticEvent.makeV7DeployStageTimerEvent(
                fields: [
                    .duration(.prepare, 111),
                    .duration(.maintenance, 2222),
                    .duration(.smoke, 333),
                    .duration(.publish, 444),
                ],
                utcTimestamp: Date(timeIntervalSince1970: 1_765_000_200),
                monotonicNanoseconds: 11,
                origin: .mainApp,
                processInstanceID: Self.processInstanceID,
                localSequence: 1
            )
        )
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
        XCTAssertEqual(snapshot.events.map(\.category), [.deployment])

        let line = DiagnosticsEventDisplayFormatter.line(try XCTUnwrap(snapshot.events.first))
        XCTAssertTrue(line.contains("deploy.stage_timed"))
        XCTAssertTrue(line.contains("prepare_ms=111"))
        XCTAssertTrue(line.contains("maintenance_ms=2222"))
        XCTAssertTrue(line.contains("smoke_ms=333"))
        XCTAssertTrue(line.contains("publish_ms=444"))
    }

    private func makeRoot() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "rime-perf-107-app-surface-\(UUID().uuidString)"
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
