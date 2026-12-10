import UIKit
import XCTest

import struct os.OSAllocatedUnfairLock

@testable import KeyboardCore

nonisolated final class PasteProbeRunnerTests: XCTestCase {
    @MainActor
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "paste-probe-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    @MainActor
    private func makeCaptureLogger(
        displayEnabled: Bool
    ) -> (logger: Logger, lines: () async -> [String]) {
        let recorder = CaptureRecorder()
        let logger = Logger(
            configuration: LoggerWriterConfiguration(
                persistence: LoggerPersistence(
                    isCategoryEnabled: { category in
                        category == .display ? displayEnabled : true
                    },
                    readLines: { recorder.read() },
                    persist: { updated, _ in recorder.write(updated) },
                    clear: { recorder.clear() }
                )
            )
        )
        return (
            logger,
            {
                logger.requestFlush()
                _ = await logger.snapshotForTesting()
                return recorder.read()
            }
        )
    }

    @MainActor
    func testDecisionLogsOffAndEachMode() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let runner = PasteProbeRunner(pasteboard: FakePasteboardProbe())
        let (capture, readLines) = makeCaptureLogger(displayEnabled: true)
        let original = Logger.shared
        Logger.replaceSharedForTesting(capture)
        defer { Logger.replaceSharedForTesting(original) }

        runner.runIfEnabled(defaults: defaults)
        for mode in PasteProbeMode.allCases {
            defaults.set(mode.rawValue, forKey: PasteProbeSettings.modeKey)
            runner.runIfEnabled(defaults: defaults)
        }
        defaults.set("private-invalid-value", forKey: PasteProbeSettings.modeKey)
        runner.runIfEnabled(defaults: defaults)
        let decisions = await readLines().filter { $0.contains("paste.probe.decision") }
        let expected =
            ["raw=<missing> mode=off"]
            + PasteProbeMode.allCases.map {
                "raw=\($0.rawValue) mode=\($0.logLabel)"
            }
            + ["raw=<invalid> mode=off"]
        XCTAssertFalse(decisions.contains { $0.contains("private-invalid-value") })
        XCTAssertEqual(decisions.count, expected.count)
        for (line, fields) in zip(decisions, expected) {
            XCTAssertTrue(line.contains(fields), line)
        }
    }

    @MainActor
    func testOffModeTouchesZeroPasteboardAPIsAndWritesNoJournal() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let fake = FakePasteboardProbe()
        let runner = PasteProbeRunner(pasteboard: fake)
        let (capture, readLines) = makeCaptureLogger(displayEnabled: true)
        let original = Logger.shared
        Logger.replaceSharedForTesting(capture)
        defer { Logger.replaceSharedForTesting(original) }

        XCTAssertEqual(PasteProbeSettings.currentMode(defaults: defaults), .off)
        runner.runIfEnabled(defaults: defaults)

        XCTAssertEqual(fake.calls, [])
        XCTAssertEqual(runner.appearanceSequence, 0)
        let lines = await readLines()
        XCTAssertEqual(lines.filter { $0.contains("paste.probe.decision") }.count, 1)
        XCTAssertFalse(lines.contains { $0.contains("paste.probe mode=") })
    }

    @MainActor
    func testModeACallsOnlyHasStringsOncePerAppearanceAndLogs() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(PasteProbeMode.hasStrings.rawValue, forKey: PasteProbeSettings.modeKey)

        let fake = FakePasteboardProbe(hasStringsValue: true)
        let runner = PasteProbeRunner(pasteboard: fake)
        let (capture, readLines) = makeCaptureLogger(displayEnabled: true)
        let original = Logger.shared
        Logger.replaceSharedForTesting(capture)
        defer { Logger.replaceSharedForTesting(original) }

        runner.runIfEnabled(defaults: defaults)
        runner.runIfEnabled(defaults: defaults)

        XCTAssertEqual(fake.calls, [.hasStrings, .hasStrings])
        XCTAssertEqual(runner.appearanceSequence, 2)
        let lines = await readLines().filter { $0.contains("paste.probe mode=") }
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("paste.probe mode=A_hasStrings seq=1 value=true"), lines[0])
        XCTAssertTrue(lines[1].contains("paste.probe mode=A_hasStrings seq=2 value=true"), lines[1])
    }

    @MainActor
    func testModeBCallsOnlyChangeCountOncePerAppearanceAndLogs() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(PasteProbeMode.changeCount.rawValue, forKey: PasteProbeSettings.modeKey)

        let fake = FakePasteboardProbe(changeCountValue: 42)
        let runner = PasteProbeRunner(pasteboard: fake)
        let (capture, readLines) = makeCaptureLogger(displayEnabled: true)
        let original = Logger.shared
        Logger.replaceSharedForTesting(capture)
        defer { Logger.replaceSharedForTesting(original) }

        runner.runIfEnabled(defaults: defaults)

        XCTAssertEqual(fake.calls, [.changeCount])
        XCTAssertEqual(runner.appearanceSequence, 1)
        let lines = await readLines().filter { $0.contains("paste.probe mode=") }
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("paste.probe mode=B_changeCount seq=1 value=42"), lines[0])
    }

    @MainActor
    func testModeCCallsOnlyDetectPatternsOncePerAppearanceAndLogs() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(PasteProbeMode.detectPatterns.rawValue, forKey: PasteProbeSettings.modeKey)

        let fake = FakePasteboardProbe(detectedPatternCount: 1)
        let runner = PasteProbeRunner(pasteboard: fake)
        let (capture, readLines) = makeCaptureLogger(displayEnabled: true)
        let original = Logger.shared
        Logger.replaceSharedForTesting(capture)
        defer { Logger.replaceSharedForTesting(original) }

        runner.runIfEnabled(defaults: defaults)
        try await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertEqual(fake.calls, [.detectPatterns])
        XCTAssertEqual(runner.appearanceSequence, 1)
        let lines = await readLines().filter { $0.contains("paste.probe mode=") }
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("paste.probe mode=C_detectPatterns seq=1 value=patterns:1"), lines[0])
    }

    @MainActor
    func testModeDFullReadCallsOnlyStringOnceAndNeverStoresContent() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(PasteProbeMode.fullRead.rawValue, forKey: PasteProbeSettings.modeKey)

        let secret = "SECRET_CLIPBOARD_TOKEN_XYZ"
        let fake = FakePasteboardProbe(stringValue: secret)
        let runner = PasteProbeRunner(pasteboard: fake)
        let (capture, readLines) = makeCaptureLogger(displayEnabled: true)
        let original = Logger.shared
        Logger.replaceSharedForTesting(capture)
        defer { Logger.replaceSharedForTesting(original) }

        runner.runIfEnabled(defaults: defaults)

        XCTAssertEqual(fake.calls, [.readString])
        XCTAssertEqual(runner.lastRecordedLength, secret.count)
        let lines = await readLines().filter { $0.contains("paste.probe mode=") }
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("paste.probe mode=D_fullRead seq=1 value=len:\(secret.count)"), lines[0])
        XCTAssertFalse(lines[0].contains(secret))
    }

    @MainActor
    func testDisabledDisplayCategoryProducesNoJournalWrite() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(PasteProbeMode.hasStrings.rawValue, forKey: PasteProbeSettings.modeKey)

        let fake = FakePasteboardProbe(hasStringsValue: true)
        let runner = PasteProbeRunner(pasteboard: fake)
        let (capture, readLines) = makeCaptureLogger(displayEnabled: false)
        let original = Logger.shared
        Logger.replaceSharedForTesting(capture)
        defer { Logger.replaceSharedForTesting(original) }

        runner.runIfEnabled(defaults: defaults)

        XCTAssertEqual(fake.calls, [.hasStrings])
        let lines = await readLines()
        XCTAssertTrue(lines.isEmpty)
    }
}

@MainActor
private final class FakePasteboardProbe: PasteboardProbing {
    enum Call: Equatable {
        case hasStrings
        case changeCount
        case detectPatterns
        case readString
    }

    var calls: [Call] = []
    private let hasStringsValue: Bool
    private let changeCountValue: Int
    private let detectedPatternCount: Int
    private let stringValue: String?

    init(
        hasStringsValue: Bool = false,
        changeCountValue: Int = 0,
        detectedPatternCount: Int = 0,
        stringValue: String? = nil
    ) {
        self.hasStringsValue = hasStringsValue
        self.changeCountValue = changeCountValue
        self.detectedPatternCount = detectedPatternCount
        self.stringValue = stringValue
    }

    var hasStrings: Bool {
        calls.append(.hasStrings)
        return hasStringsValue
    }

    var changeCount: Int {
        calls.append(.changeCount)
        return changeCountValue
    }

    func detectProbableWebURLPattern() async throws -> Int {
        calls.append(.detectPatterns)
        return detectedPatternCount
    }

    func readString() -> String? {
        calls.append(.readString)
        return stringValue
    }
}

private nonisolated final class CaptureRecorder: Sendable {
    private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])

    func read() -> [String] {
        lines.withLock { $0 }
    }

    func write(_ updated: [String]) {
        lines.withLock { $0 = updated }
    }

    func clear() {
        lines.withLock { $0 = [] }
    }
}
