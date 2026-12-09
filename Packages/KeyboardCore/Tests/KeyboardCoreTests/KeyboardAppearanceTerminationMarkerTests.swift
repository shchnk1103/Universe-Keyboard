import XCTest

@testable import KeyboardCore

/// PERF-107-IOS17-P0-FIX-001 (P0-b): extension termination visibility.
///
/// The marker writes one bounded, content-free record per appearance boundary
/// into a durable store. The next cold start pairs the previous session's
/// "appearance began" with its "appearance ended" and classifies the exit:
/// a graceful teardown versus a suspected watchdog / JetSam kill.
final class KeyboardAppearanceTerminationMarkerTests: XCTestCase {

    private func makeMarker(
        store: InMemoryKeyboardAppearanceTerminationStore = InMemoryKeyboardAppearanceTerminationStore()
    ) -> KeyboardAppearanceTerminationMarker {
        KeyboardAppearanceTerminationMarker(store: store)
    }

    // MARK: - Record writing

    func testRecordingAppearanceBeganStoresABoundedRecord() {
        let store = InMemoryKeyboardAppearanceTerminationStore()
        let marker = makeMarker(store: store)

        marker.recordAppearanceBegan(
            processInstanceID: "process-A",
            processStartUptime: 100,
            timestamp: 1_000)

        let record = marker.lastRecord()
        XCTAssertEqual(record?.phase, .appeared)
        XCTAssertNil(record?.reason)
        XCTAssertEqual(record?.processInstanceID, "process-A")
        XCTAssertEqual(record?.processStartUptime, 100)
        XCTAssertEqual(record?.timestamp, 1_000)
    }

    func testRecordingAppearanceEndedStoresTheReason() {
        let store = InMemoryKeyboardAppearanceTerminationStore()
        let marker = makeMarker(store: store)

        marker.recordAppearanceEnded(
            reason: .viewWillDisappear,
            processInstanceID: "process-A",
            processStartUptime: 100,
            timestamp: 2_000)

        let record = marker.lastRecord()
        XCTAssertEqual(record?.phase, .ended)
        XCTAssertEqual(record?.reason, .viewWillDisappear)
        XCTAssertEqual(record?.processInstanceID, "process-A")
    }

    func testTheRecordSurvivesANewMarkerOverTheSameStore() {
        let store = InMemoryKeyboardAppearanceTerminationStore()
        makeMarker(store: store).recordAppearanceBegan(
            processInstanceID: "process-A",
            processStartUptime: 100,
            timestamp: 1_000)

        // A new process reads the durable record through a fresh marker.
        let nextProcess = makeMarker(store: store)
        XCTAssertEqual(nextProcess.lastRecord()?.processInstanceID, "process-A")
        XCTAssertEqual(nextProcess.lastRecord()?.phase, .appeared)
    }

    // MARK: - Pairing across processes

    func testPreviousProcessThatEndedItsAppearanceIsANormalExit() {
        let store = InMemoryKeyboardAppearanceTerminationStore()
        makeMarker(store: store).recordAppearanceEnded(
            reason: .viewWillDisappear,
            processInstanceID: "process-A",
            processStartUptime: 100,
            timestamp: 1_000)

        let nextProcess = makeMarker(store: store)
        XCTAssertEqual(
            nextProcess.classifyPreviousSession(currentProcessStartUptime: 500),
            .normalExit)
    }

    func testPreviousProcessThatNeverEndedItsAppearanceIsSuspectedAbnormalTermination() {
        let store = InMemoryKeyboardAppearanceTerminationStore()
        makeMarker(store: store).recordAppearanceBegan(
            processInstanceID: "process-A",
            processStartUptime: 100,
            timestamp: 1_000)

        let nextProcess = makeMarker(store: store)
        XCTAssertEqual(
            nextProcess.classifyPreviousSession(currentProcessStartUptime: 500),
            .suspectedAbnormalTermination,
            "a previous process that began an appearance and never ended it was killed")
    }

    func testTheSameProcessIsNeverReportedAsAnAbnormalTermination() {
        let store = InMemoryKeyboardAppearanceTerminationStore()
        let marker = makeMarker(store: store)
        marker.recordAppearanceBegan(
            processInstanceID: "process-A",
            processStartUptime: 100,
            timestamp: 1_000)

        // The system reused the extension process: the record belongs to the
        // process that is still running, so nothing is abnormal.
        XCTAssertEqual(
            marker.classifyPreviousSession(currentProcessStartUptime: 100),
            .unknown)
    }

    func testNoRecordIsUnknown() {
        let marker = makeMarker()
        XCTAssertNil(marker.lastRecord())
        XCTAssertEqual(marker.classifyPreviousSession(currentProcessStartUptime: 100), .unknown)
    }

    func testAConsumedOutcomeIsNotReportedTwice() {
        let store = InMemoryKeyboardAppearanceTerminationStore()
        makeMarker(store: store).recordAppearanceBegan(
            processInstanceID: "process-A",
            processStartUptime: 100,
            timestamp: 1_000)

        let nextProcess = makeMarker(store: store)
        XCTAssertEqual(
            nextProcess.classifyPreviousSession(currentProcessStartUptime: 500),
            .suspectedAbnormalTermination)
        nextProcess.clearLastRecord()

        let afterClear = makeMarker(store: store)
        XCTAssertNil(afterClear.lastRecord())
        XCTAssertEqual(
            afterClear.classifyPreviousSession(currentProcessStartUptime: 600),
            .unknown,
            "the outcome must be reported once, not on every cold start")
    }

    // MARK: - Boundedness

    func testTheStoredPayloadCarriesNoFreeFormContent() {
        let store = InMemoryKeyboardAppearanceTerminationStore()
        let marker = makeMarker(store: store)
        marker.recordAppearanceEnded(
            reason: .controllerDeinit,
            processInstanceID: "process-A",
            processStartUptime: 100,
            timestamp: 1_000)

        let raw = store.string(forKey: KeyboardAppearanceTerminationMarker.storageKey)
        XCTAssertNotNil(raw)
        // The payload is a closed vocabulary: the only strings it can carry are
        // the phase, the reason, the process id and the timestamps.
        let record = try? JSONDecoder().decode(
            KeyboardAppearanceTerminationRecord.self,
            from: Data(base64Encoded: raw ?? "") ?? Data()
        )
        XCTAssertEqual(record?.reason, .controllerDeinit)
        XCTAssertEqual(record?.phase, .ended)
    }

    func testTheReasonVocabularyIsClosed() {
        XCTAssertEqual(
            KeyboardAppearanceTerminationReason.allCases.map(\.rawValue).sorted(),
            ["deinit", "view_will_disappear"])
        XCTAssertEqual(
            KeyboardAppearanceTerminationPhase.allCases.map(\.rawValue).sorted(),
            ["appeared", "ended"])
        XCTAssertEqual(
            KeyboardAppearanceTerminationOutcome.allCases.map(\.rawValue).sorted(),
            ["normal_exit", "suspected_abnormal_termination", "unknown"])
    }
}
