import Foundation
import KeyboardCore
import KeyboardPreviewUI
import UIKit
import XCTest
import os

/// PASTE-BAR-LIVE-REFRESH-001: version-only refresh on new copies.
/// All tests inject the reader; nothing here touches the real pasteboard.
nonisolated final class PastePreviewLiveRefreshTests: XCTestCase {
    /// Version + text fake. `version` is the only thing the monitor reads.
    private final class VersionedReader: ClipboardPreviewReading, @unchecked Sendable {
        private struct State {
            var version: Int
            var text: String?
            var reads = 0
            var versionReads = 0
        }
        private let state: OSAllocatedUnfairLock<State>

        init(version: Int, text: String?) {
            state = OSAllocatedUnfairLock(initialState: State(version: version, text: text))
        }

        var version: Int {
            get { state.withLock { $0.version } }
            set { state.withLock { $0.version = newValue } }
        }
        var text: String? {
            get { state.withLock { $0.text } }
            set { state.withLock { $0.text = newValue } }
        }
        var readCount: Int { state.withLock { $0.reads } }
        var versionReadCount: Int { state.withLock { $0.versionReads } }

        func read() -> ClipboardPreviewResult {
            let text = state.withLock { snapshot -> String? in
                snapshot.reads += 1
                return snapshot.text
            }
            guard let text else { return .denied }
            return ClipboardPreviewFormatter.makeResult(text)
        }

        func changeCount() -> Int? {
            state.withLock { snapshot -> Int? in
                snapshot.versionReads += 1
                return snapshot.version
            }
        }
    }

    private final class MemorySuppressStore: PastePreviewSuppressStoring, @unchecked Sendable {
        private let value = OSAllocatedUnfairLock<Int?>(initialState: nil)
        func suppressedCount() -> Int? { value.withLock { $0 } }
        func suppress(_ changeCount: Int, reason: PastePreviewSuppressReason) {
            value.withLock { $0 = changeCount }
        }
    }

    @MainActor
    private func makeSession(_ reader: any ClipboardPreviewReading) -> PasteToolbarSession {
        let session = PasteToolbarSession()
        session.previewReader = reader
        session.isEligible = { true }
        session.probeSwitchEnabled = { true }
        session.probeFullAccess = { true }
        session.suppressStore = MemorySuppressStore()
        session.previewPersistence = NoopPastePreviewPersistence()
        session.commit = { _ in .inserted }
        return session
    }

    @MainActor
    private func waitForRead(_ session: PasteToolbarSession, atLeast count: Int) async {
        for _ in 0..<200 where session.preview == .reading { try? await Task.sleep(for: .milliseconds(5)) }
        _ = count
    }

    /// Stationary keyboard + one copy: the ready preview for the old version is
    /// dropped and the new version is read once.
    @MainActor
    func testStationaryCopyInvalidatesAndReadsNewVersionOnce() async {
        let reader = VersionedReader(version: 10, text: "第一条")
        let session = makeSession(reader)
        session.noteAppearance()
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 1)
        guard case .ready(let first) = session.preview, case .text(let firstText, _, _) = first else {
            return XCTFail("first read must be ready")
        }
        XCTAssertEqual(firstText, "第一条")

        reader.version = 11
        reader.text = "第二条"
        session.observeExternalChangeCount(11)
        XCTAssertEqual(session.preview, .notRead, "stale text must be dropped immediately")

        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 2)
        guard case .ready(let second) = session.preview, case .text(let secondText, _, _) = second else {
            return XCTFail("new version must be read")
        }
        XCTAssertEqual(secondText, "第二条")
        XCTAssertEqual(reader.readCount, 2)
    }

    /// Same version observed again (repeated ticks / refresh) is a no-op.
    @MainActor
    func testSameVersionIsANoOp() async {
        let reader = VersionedReader(version: 20, text: "同一条")
        let session = makeSession(reader)
        session.noteAppearance()
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 1)
        let previewBefore = session.preview

        session.observeExternalChangeCount(20)
        XCTAssertEqual(session.preview, previewBefore)
        XCTAssertEqual(reader.readCount, 1)
    }

    /// Already-suppressed version stays suppressed: no re-arm, no read.
    @MainActor
    func testSuppressedVersionStaysSuppressed() async {
        let reader = VersionedReader(version: 30, text: "旧内容")
        let session = makeSession(reader)
        session.suppressStore.suppress(30, reason: .pasted)
        session.noteAppearance()
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 0)

        session.observeExternalChangeCount(30)
        XCTAssertEqual(session.preview, .suppressed)
        XCTAssertEqual(reader.readCount, 0)
    }

    /// Re-arm after a prior dismissal: a new version must be offered again.
    @MainActor
    func testNewVersionRearmsAfterDismissal() async {
        let reader = VersionedReader(version: 40, text: "第一条")
        let session = makeSession(reader)
        session.noteAppearance()
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 1)
        session.didInstallPreview()
        session.closePreview()
        XCTAssertEqual(session.preview, .unavailable)

        reader.version = 41
        reader.text = "新一条"
        session.observeExternalChangeCount(41)
        XCTAssertEqual(session.preview, .notRead, "a new version must re-arm after dismissal")
    }

    /// Denied / empty reads do not latch: the next version re-arms.
    @MainActor
    func testDeniedReadRearmsOnNewVersion() async {
        let reader = VersionedReader(version: 50, text: nil)
        let session = makeSession(reader)
        session.noteAppearance()
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 1)
        XCTAssertEqual(session.preview, .unavailable)

        reader.version = 51
        reader.text = "允许后"
        session.observeExternalChangeCount(51)
        XCTAssertEqual(session.preview, .notRead)
    }

    /// Typing/composing defers the transition until the UI is idle.
    @MainActor
    func testOccupiedUIDefersReArmUntilIdle() async {
        let reader = VersionedReader(version: 60, text: "第一条")
        let session = makeSession(reader)
        session.noteAppearance()
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 1)
        let previewBefore = session.preview

        session.hasOccupiedUI = { true }
        reader.version = 61
        session.observeExternalChangeCount(61)
        XCTAssertEqual(session.preview, previewBefore, "must not disturb an occupied UI")

        session.hasOccupiedUI = { false }
        session.resumeDeferredExternalChangeIfIdle()
        XCTAssertEqual(session.preview, .notRead)
    }

    /// Rapid copies: only the last version survives; no stale text is shown.
    @MainActor
    func testRapidCopiesNeverKeepStaleText() async {
        let reader = VersionedReader(version: 70, text: "第一条")
        let session = makeSession(reader)
        session.noteAppearance()
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 1)

        reader.version = 71
        session.observeExternalChangeCount(71)
        reader.version = 72
        session.observeExternalChangeCount(72)
        XCTAssertEqual(session.preview, .notRead)

        reader.text = "最后一条"
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 2)
        guard case .ready(let result) = session.preview, case .text(let text, _, _) = result else {
            return XCTFail("latest version must be read")
        }
        XCTAssertEqual(text, "最后一条")
    }

    /// Quality fix: a denied version is remembered; repeated ticks for the same
    /// changeCount must not re-issue a full read, and the state stays
    /// `.unavailable` (attempted-and-refused), never `.notRead` (never tried).
    @MainActor
    func testDeniedVersionIsNotRetriedByRepeatedTicks() async {
        let reader = VersionedReader(version: 100, text: nil)
        let session = makeSession(reader)
        session.noteAppearance()
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 1)
        XCTAssertEqual(session.preview, .unavailable)
        XCTAssertEqual(reader.readCount, 1)
        XCTAssertEqual(session.lastAttemptedChangeCount, 100)

        for _ in 0..<5 {
            session.observeExternalChangeCount(100)
            session.startPreviewIfNeeded()
        }
        XCTAssertEqual(reader.readCount, 1, "same denied version must not be read again")
        XCTAssertEqual(session.preview, .unavailable, "refusal must stay visible as attempted")
    }

    /// A genuinely new version clears the refusal and is attempted once.
    @MainActor
    func testNewVersionRetriesAfterDenial() async {
        let reader = VersionedReader(version: 110, text: nil)
        let session = makeSession(reader)
        session.noteAppearance()
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 1)
        XCTAssertEqual(reader.readCount, 1)

        reader.version = 111
        reader.text = "允许后"
        session.observeExternalChangeCount(111)
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 2)
        guard case .ready(let result) = session.preview, case .text(let text, _, _) = result else {
            return XCTFail("new version after denial must be read")
        }
        XCTAssertEqual(text, "允许后")
        XCTAssertEqual(reader.readCount, 2)
        XCTAssertNil(session.lastAttemptedChangeCount)
    }

    /// A denial must not poison later normal reads on subsequent versions.
    @MainActor
    func testDenialDoesNotAffectLaterNormalReads() async {
        let reader = VersionedReader(version: 120, text: nil)
        let session = makeSession(reader)
        session.noteAppearance()
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 1)

        reader.version = 121
        reader.text = "第一条"
        session.observeExternalChangeCount(121)
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 2)

        reader.version = 122
        reader.text = "第二条"
        session.observeExternalChangeCount(122)
        session.startPreviewIfNeeded()
        await waitForRead(session, atLeast: 3)
        guard case .ready(let result) = session.preview, case .text(let text, _, _) = result else {
            return XCTFail("later reads must stay normal")
        }
        XCTAssertEqual(text, "第二条")
        XCTAssertEqual(reader.readCount, 3)
    }

    /// Quality R1: a read that exceeds the 500 ms window is discarded without a
    /// result; the version must still be remembered so the next tick does not
    /// restart a full read for the same changeCount.
    @MainActor
    func testTimedOutReadIsNotRetriedForSameVersion() async {
        let reader = SlowReader(version: 130, delay: 0.75)
        let session = makeSession(reader)
        session.noteAppearance()
        session.startPreviewIfNeeded()
        // Let the normal window expire and the discard run.
        try? await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(session.preview, .unavailable)
        XCTAssertEqual(reader.readCount, 1)
        XCTAssertEqual(session.lastAttemptedChangeCount, 130)

        for _ in 0..<3 {
            session.observeExternalChangeCount(130)
            session.startPreviewIfNeeded()
        }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(reader.readCount, 1, "timed-out version must not be re-read")

        reader.version = 131
        reader.delay = 0
        session.observeExternalChangeCount(131)
        session.startPreviewIfNeeded()
        for _ in 0..<200 where session.preview == .reading { try? await Task.sleep(for: .milliseconds(5)) }
        guard case .ready = session.preview else {
            return XCTFail("a new version must be retried")
        }
        XCTAssertEqual(reader.readCount, 2)
    }

    /// Presentation: the in-place update animates normally and skips animation
    /// under Reduce Motion, while keeping the same view instance.
    @MainActor
    func testPreviewUpdateRespectsReduceMotion() {
        let view = PastePreviewView(summary: "第一条", isLink: false)
        view.isReduceMotionEnabled = { false }
        view.update(summary: "第二条", isLink: false)
        XCTAssertTrue(view.lastUpdateWasAnimated)
        XCTAssertEqual(view.contentRevision, 1)

        view.isReduceMotionEnabled = { true }
        view.update(summary: "链接", isLink: true)
        XCTAssertFalse(view.lastUpdateWasAnimated)
        XCTAssertEqual(view.contentRevision, 2)
        XCTAssertTrue(view.accessibilityLabel?.contains("链接") ?? false)
    }

    /// Monitor: idempotent start, version-only sampling, and a closed gate stops it.
    @MainActor
    func testMonitorStartIsIdempotentAndGateStops() {
        let reader = VersionedReader(version: 80, text: "x")
        let monitor = PastePreviewLiveRefreshMonitor(reader: reader)
        var observed: [Int] = []
        monitor.onVersionChange = { observed.append($0) }
        monitor.canRun = { true }

        monitor.start()
        monitor.start()
        XCTAssertTrue(monitor.isRunning)
        XCTAssertEqual(monitor.sampleNow(), 80)
        XCTAssertEqual(observed, [80])
        XCTAssertEqual(reader.readCount, 0, "monitor must never read text")

        monitor.canRun = { false }
        XCTAssertNil(monitor.sampleNow())
        monitor.start()
        XCTAssertFalse(monitor.isRunning, "a closed gate must refuse to restart")
        monitor.stop()
        XCTAssertFalse(monitor.isRunning)
    }

    /// Reader whose `read()` deliberately exceeds the 500 ms normal window.
    private final class SlowReader: ClipboardPreviewReading, @unchecked Sendable {
        private let state: OSAllocatedUnfairLock<(version: Int, delay: TimeInterval, reads: Int)>

        init(version: Int, delay: TimeInterval) {
            state = OSAllocatedUnfairLock(initialState: (version, delay, 0))
        }

        var version: Int {
            get { state.withLock { $0.version } }
            set { state.withLock { $0.version = newValue } }
        }
        var delay: TimeInterval {
            get { state.withLock { $0.delay } }
            set { state.withLock { $0.delay = newValue } }
        }
        var readCount: Int { state.withLock { $0.reads } }

        func read() -> ClipboardPreviewResult {
            let delay = state.withLock { snapshot -> TimeInterval in
                snapshot.reads += 1
                return snapshot.delay
            }
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            return ClipboardPreviewFormatter.makeResult("慢读完成")
        }

        func changeCount() -> Int? { state.withLock { $0.version } }
    }

    /// PB6 isolation: while the DEBUG probe holds the gate, the product session
    /// performs zero reads even on appearance.
    @MainActor
    func testProbeGateBlocksProductReads() {
        #if DEBUG
            let reader = VersionedReader(version: 90, text: "诊断期间")
            let session = makeSession(reader)
            PasteSixProbeAccessGate.shared.setActive(true)
            defer { PasteSixProbeAccessGate.shared.setActive(false) }
            session.noteAppearance()
            session.startPreviewIfNeeded()
            XCTAssertEqual(reader.readCount, 0)
            XCTAssertEqual(session.preview, .notRead)
        #endif
    }
}
