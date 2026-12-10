import Foundation
import XCTest

@testable import KeyboardCore

/// PERF-107-IOS17-P0-FIX-001 (P0-b): the bounded "appearance ended" entries.
///
/// The writer publishes one journal entry per appearance boundary and one
/// `Logger` line. The journal entry must stay inside the pinned vocabulary:
/// the existing `presentation.frame` code and the existing bounded field
/// kinds. No new `DiagnosticEvent` case and no new field kind are introduced.
final class KeyboardAppearanceTerminationWriterTests: XCTestCase {

    func testTheWriterUsesTheExistingPresentationFrameCode() {
        XCTAssertEqual(
            KeyboardAppearanceTerminationWriter.eventCode,
            .presentationFrame,
            "the appearance boundary must reuse an existing event code")
    }

    func testRecordingAppearanceBeganWritesOneBoundedEntry() async throws {
        let (runtime, rootURL) = try await makeRuntime()
        defer { cleanupJournalRoot(rootURL) }
        let writer = KeyboardAppearanceTerminationWriter(journal: runtime)
        let appearanceID = UUID()
        writer.setAppearanceID(appearanceID)

        writer.recordAppearanceBegan()
        runtime.requestFlush()

        let snapshot = try await waitForEvent(runtime: runtime, at: rootURL)
        let events = snapshot.events.filter { $0.code == .presentationFrame }
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.appearanceID, appearanceID)
        XCTAssertEqual(events.first?.category, .display)
        // The entry is bounded: one clamped appearance ordinal, nothing else.
        XCTAssertEqual(events.first?.fields.count, 1)
        guard case let .count(metric, value)? = events.first?.fields.first else {
            return XCTFail("the appearance boundary must carry a bounded count field")
        }
        XCTAssertEqual(metric, .appearanceOrdinal)
        XCTAssertEqual(value, 1)
    }

    func testRecordingAppearanceEndedWritesOneBoundedEntry() async throws {
        let (runtime, rootURL) = try await makeRuntime()
        defer { cleanupJournalRoot(rootURL) }
        let writer = KeyboardAppearanceTerminationWriter(journal: runtime)

        writer.recordAppearanceEnded(reason: .viewWillDisappear)
        runtime.requestFlush()

        let snapshot = try await waitForEvent(runtime: runtime, at: rootURL)
        let events = snapshot.events.filter { $0.code == .presentationFrame }
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.fields.count, 1)
    }

    func testTheSuspectedAbnormalOutcomeCarriesTheExistingFlag() async throws {
        let (runtime, rootURL) = try await makeRuntime()
        defer { cleanupJournalRoot(rootURL) }
        let writer = KeyboardAppearanceTerminationWriter(journal: runtime)

        writer.recordPreviousSessionOutcome(.suspectedAbnormalTermination)
        runtime.requestFlush()

        let snapshot = try await waitForEvent(runtime: runtime, at: rootURL)
        let events = snapshot.events.filter { $0.code == .presentationFrame }
        XCTAssertEqual(events.count, 1)
        guard case let .flag(flag, value)? = events.first?.fields.last else {
            return XCTFail("the abnormal-termination outcome must carry an existing flag field")
        }
        XCTAssertEqual(flag, .isHighFidelityEnabled)
        XCTAssertTrue(value)
    }

    func testANormalOutcomeDoesNotRaiseTheAbnormalFlag() async throws {
        let (runtime, rootURL) = try await makeRuntime()
        defer { cleanupJournalRoot(rootURL) }
        let writer = KeyboardAppearanceTerminationWriter(journal: runtime)

        writer.recordPreviousSessionOutcome(.normalExit)
        runtime.requestFlush()

        let snapshot = try await waitForEvent(runtime: runtime, at: rootURL)
        let events = snapshot.events.filter { $0.code == .presentationFrame }
        XCTAssertEqual(events.count, 1)
        guard case let .flag(flag, value)? = events.first?.fields.last else {
            return XCTFail("the normal outcome must carry an existing flag field")
        }
        XCTAssertEqual(flag, .isHighFidelityEnabled)
        XCTAssertFalse(value)
    }

    func testAWriterWithoutAJournalRuntimeIsInert() {
        // The extension degrades to "no visibility" when the App Group suite
        // is unavailable; the writer must never crash on the way out.
        let writer = KeyboardAppearanceTerminationWriter(journal: nil)
        writer.recordAppearanceBegan()
        writer.recordAppearanceEnded(reason: .controllerDeinit)
        writer.recordPreviousSessionOutcome(.suspectedAbnormalTermination)
    }

    // MARK: - Helpers

    private func makeRuntime() async throws -> (DiagnosticsJournalRuntime, URL) {
        let rootURL = makeTemporaryDirectory()
        let rootWriter = DiagnosticsJournalWriter(
            rootURL: rootURL,
            origin: .mainApp,
            processInstanceID: UUID(),
            isMainAppWriter: true
        )
        try await rootWriter.prepareRootIfOwnedByMainApp()
        let runtime = DiagnosticsJournalRuntime(
            origin: .keyboardExtension,
            isMainAppWriter: false,
            rootURL: { rootURL },
            isCategoryEnabled: { _ in true },
            flushDelay: 5
        )
        return (runtime, rootURL)
    }

    private func makeTemporaryDirectory() -> URL {
        var base = FileManager.default.temporaryDirectory
        if let path = ProcessInfo.processInfo.environment["DIAG_FLUSH_TEST_ROOT"], !path.isEmpty {
            base = URL(fileURLWithPath: path, isDirectory: true)
        }
        let directory = base.appendingPathComponent("AppearanceTerminationWriterTests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func cleanupJournalRoot(_ root: URL) {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private func waitForEvent(
        runtime: DiagnosticsJournalRuntime,
        at rootURL: URL
    ) async throws -> DiagnosticsJournalSnapshot {
        let reader = DiagnosticsJournalReader(rootURL: rootURL)
        for _ in 0..<100 {
            if let snapshot = try? await reader.latest(), !snapshot.events.isEmpty {
                return snapshot
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for the appearance-termination record")
        return try await reader.latest()
    }
}
