import Foundation
import KeyboardCore
import XCTest

@testable import Universe_Keyboard

/// REL-106: the paired main-App surface must read and display a v7 Tier A
/// first-key record instead of dropping the page. The writer, the reader and the
/// display formatter are exercised together because the export is what a mailed
/// log is actually read through.
final class FirstKeyDiagnosticsAppSurfaceTests: XCTestCase {

    private static let processInstanceID = UUID(uuidString: "00000000-0000-0000-0000-00000000B106")!
    private static let appearanceID = UUID(uuidString: "00000000-0000-0000-0000-00000000C106")!

    func testV7FirstKeyRecordReadsCompleteAndDisplaysEverySegment() async throws {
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
            DiagnosticEvent.makeV7FirstKeyEvent(
                code: .inputAction,
                fields: [
                    .duration(.firstKeyTotal, 412),
                    .duration(.rimeProcessKey, 31),
                    .duration(.rimeOutputCollect, 2),
                    .duration(.uiApply, 9),
                    .duration(.commit, 4),
                    .count(.appearanceOrdinal, 1),
                    .deviceClass(.a14A15),
                ],
                utcTimestamp: Date(timeIntervalSince1970: 1_765_000_000),
                monotonicNanoseconds: 7,
                origin: .keyboardExtension,
                processInstanceID: Self.processInstanceID,
                localSequence: 1,
                appearanceID: Self.appearanceID,
                actionSequence: 2
            )
        )
        let writer = DiagnosticsJournalWriter(
            rootURL: rootURL,
            origin: .keyboardExtension,
            processInstanceID: Self.processInstanceID,
            isMainAppWriter: false,
            writerVersion: .pairedBuild
        )
        try await writer.append([event])

        let snapshot = try await DiagnosticsJournalReader(rootURL: rootURL).latest()
        XCTAssertTrue(snapshot.completeness.isComplete)
        XCTAssertEqual(snapshot.events.map(\.code), [.inputAction])
        XCTAssertEqual(snapshot.events.map(\.schemaVersion), [7])
        XCTAssertEqual(snapshot.events.first?.fields, event.fields)

        let line = DiagnosticsEventDisplayFormatter.line(try XCTUnwrap(snapshot.events.first))
        XCTAssertTrue(line.contains("input.action"))
        XCTAssertTrue(line.contains("first_key_total_ms=412"))
        XCTAssertTrue(line.contains("rime_process_key_ms=31"))
        XCTAssertTrue(line.contains("rime_output_collect_ms=2"))
        XCTAssertTrue(line.contains("ui_apply_ms=9"))
        XCTAssertTrue(line.contains("commit_ms=4"))
        XCTAssertTrue(line.contains("appearance_ordinal=1"))
        XCTAssertTrue(line.contains("device_class=a14A15"))
    }

    private func makeRoot() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "rel106-app-surface-\(UUID().uuidString)"
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
