import Foundation
import XCTest

nonisolated final class PasteSixProbeTests: XCTestCase {
    @MainActor
    func testModesAreMutuallyExclusiveAndDefaultOff() async {
        let pasteboard = FakePasteSixProbePasteboard()
        let runner = makeRunner(pasteboard)

        XCTAssertEqual(pasteboard.accessCount, 0)
        runner.select(.hasStrings)
        XCTAssertEqual(pasteboard.accessCount, 0, "Selecting a mode must not touch the pasteboard.")

        runner.runSelectedMode()
        XCTAssertEqual(pasteboard.hasStringsReads, 1)
        XCTAssertEqual(pasteboard.changeCountReads, 0)

        runner.select(.changeCount)
        XCTAssertEqual(pasteboard.accessCount, 1, "Selection stops the old mode without probing.")
        runner.runSelectedMode()
        XCTAssertEqual(pasteboard.hasStringsReads, 1)
        XCTAssertEqual(pasteboard.changeCountReads, 1)
        runner.stop()
    }

    @MainActor
    func testFullReadReturnsOnlyBooleanAndDoesNotRetainText() {
        let pasteboard = FakePasteSixProbePasteboard()
        let runner = makeRunner(pasteboard)
        var messages: [String] = []
        runner.onUpdate = { messages.append($0) }
        runner.select(.fullRead)
        runner.runSelectedMode()

        XCTAssertEqual(pasteboard.fullReadCount, 1)
        XCTAssertTrue(messages.last?.contains("fullReadContainsString=true") == true)
        XCTAssertFalse(messages.contains { $0.contains("secret") })
        runner.stop()
    }

    @MainActor
    func testForegroundPollingStopsAfterSixtySeconds() async throws {
        let pasteboard = FakePasteSixProbePasteboard()
        let runner = makeRunner(pasteboard, pollInterval: .milliseconds(5), pollLimit: 0.025)
        var messages: [String] = []
        runner.onUpdate = { messages.append($0) }
        runner.select(.foregroundPolling)
        runner.runSelectedMode()
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertGreaterThan(pasteboard.changeCountReads, 1)
        XCTAssertTrue(messages.contains { $0.contains("已达到 60 秒上限") })
        let finalReadCount = pasteboard.changeCountReads
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(pasteboard.changeCountReads, finalReadCount, "Polling must stop at its fixed limit.")
        XCTAssertTrue(messages.contains { $0.contains("samples=") })
        runner.stop()
    }

    @MainActor
    func testNotificationModeCountsWithoutReadingPasteboard() async throws {
        let pasteboard = FakePasteSixProbePasteboard()
        let runner = makeRunner(pasteboard)
        var messages: [String] = []
        runner.onUpdate = { messages.append($0) }
        runner.select(.changedNotification)
        runner.runSelectedMode()

        pasteboard.sendChangedNotification()
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(pasteboard.accessCount, 0)
        XCTAssertTrue(messages.contains("E changedNotification=1"))
        runner.stop()
        pasteboard.sendChangedNotification()
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(messages.filter { $0 == "E changedNotification=1" }.count, 1)
    }

    @MainActor
    func testCancelledPatternDetectionCannotPublishAStaleResult() async throws {
        let pasteboard = FakePasteSixProbePasteboard()
        let runner = makeRunner(pasteboard)
        var messages: [String] = []
        runner.onUpdate = { messages.append($0) }
        runner.select(.detectPatterns)
        runner.runSelectedMode()
        for _ in 0..<100 where !pasteboard.patternDetectionStarted {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(pasteboard.patternDetectionStarted)
        runner.select(.hasStrings)
        pasteboard.completePatternDetection(with: 7)
        try await Task.sleep(for: .milliseconds(10))

        XCTAssertFalse(messages.contains { $0.contains("probableWebURLPatterns") })
        runner.stop()
    }

    @MainActor
    func testPatternDetectionDisplaysOnlyThePatternCount() async throws {
        let pasteboard = FakePasteSixProbePasteboard()
        let runner = makeRunner(pasteboard)
        var messages: [String] = []
        runner.onUpdate = { messages.append($0) }
        runner.select(.detectPatterns)
        runner.runSelectedMode()
        for _ in 0..<100 where !pasteboard.patternDetectionStarted {
            try await Task.sleep(for: .milliseconds(2))
        }
        pasteboard.completePatternDetection(with: 3)
        try await Task.sleep(for: .milliseconds(10))

        XCTAssertTrue(messages.contains("C probableWebURLPatterns=3"))
        XCTAssertFalse(messages.contains { $0.contains("secret") })
        runner.stop()
    }

    @MainActor
    func testProductionReaderIsBlockedWhileProbeIsolationIsActive() {
        let reader = ClipboardPreviewReader()
        PasteSixProbeAccessGate.shared.setActive(true)
        defer { PasteSixProbeAccessGate.shared.setActive(false) }

        XCTAssertEqual(reader.read(), .unavailable)
        XCTAssertNil(reader.changeCount())
    }

    @MainActor
    private func makeRunner(
        _ pasteboard: FakePasteSixProbePasteboard,
        pollInterval: Duration = .milliseconds(500),
        pollLimit: TimeInterval = 60
    ) -> PasteSixProbeRunner {
        let runner = PasteSixProbeRunner(
            pasteboard: pasteboard,
            pollingInterval: pollInterval,
            pollingLimit: pollLimit
        )
        runner.isFullAccessAvailable = { true }
        runner.isForegroundAndVisible = { true }
        return runner
    }
}

@MainActor
private final class FakePasteSixProbePasteboard: PasteSixProbeReading {
    private(set) var hasStringsReads = 0
    private(set) var changeCountReads = 0
    private(set) var fullReadCount = 0
    private(set) var patternDetectionStarted = false
    private var patternContinuation: CheckedContinuation<Int, Error>?
    private var currentChangeCount = 40

    var accessCount: Int { hasStringsReads + changeCountReads + fullReadCount }
    var hasStrings: Bool {
        hasStringsReads += 1
        return true
    }
    var changeCount: Int {
        changeCountReads += 1
        currentChangeCount += 1
        return currentChangeCount
    }

    func hasStringAfterSingleRead() -> Bool {
        fullReadCount += 1
        return true
    }

    func detectProbableWebURLPatterns() async throws -> Int {
        patternDetectionStarted = true
        return try await withCheckedThrowingContinuation { patternContinuation = $0 }
    }

    func observeChanged(_ handler: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        return NotificationCenter.default.addObserver(
            forName: Notification.Name("PasteSixProbeTests.changed"),
            object: nil,
            queue: .main
        ) { _ in Task { @MainActor in handler() } }
    }

    func sendChangedNotification() {
        NotificationCenter.default.post(name: Notification.Name("PasteSixProbeTests.changed"), object: nil)
    }

    func completePatternDetection(with count: Int) {
        patternContinuation?.resume(returning: count)
        patternContinuation = nil
    }
}
