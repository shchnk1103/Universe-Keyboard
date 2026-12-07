import XCTest
import os

@testable import KeyboardCore

// REL-106 code-r2: the thread-affine dual-gate path must expose the same
// first-key timing surface as the synchronous fallback. Red before production
// changes: `FirstKeyRimeTimingProviding` does not exist yet.
@MainActor
final class ThreadAffineFirstKeyTimingTests: XCTestCase {

    /// Test engine with immutable timing values. It conforms to Sendable
    /// without an unchecked Sendable escape hatch (the ratchet forbids it).
    private final class TimingProbeEngine: RimeEngine, FirstKeyRimeTimingProviding, Sendable {
        let startupDurations: FirstKeyStartupPhaseDurations? = FirstKeyStartupPhaseDurations(
            setupMs: 4,
            initializeMs: 7,
            sessionMs: 9,
            schemaMs: 2
        )
        let stages: FirstKeyProcessKeyStages? = FirstKeyProcessKeyStages(
            processKeyMs: 11,
            outputCollectMs: 3
        )
        private let armCounter = OSAllocatedUnfairLock(initialState: 0)

        var armCount: Int { armCounter.withLock { $0 } }

        var firstKeyStartupPhaseDurations: FirstKeyStartupPhaseDurations? { startupDurations }

        func armFirstKeyProcessKeyStageCapture() {
            armCounter.withLock { $0 += 1 }
        }

        func takeFirstKeyProcessKeyStages() -> FirstKeyProcessKeyStages? { stages }

        func processKey(_ key: String) -> RimeOutput { RimeOutput() }
        func selectCandidate(at index: Int) -> RimeOutput { RimeOutput() }
        func selectCandidate(globalIndex index: Int) -> RimeOutput { RimeOutput() }
        func candidateWindow(from globalIndex: Int, limit: Int) -> RimeCandidateWindow {
            RimeCandidateWindow(candidates: [], startIndex: 0, nextIndex: 0, hasMoreCandidates: false)
        }
        func deleteBackward() -> RimeOutput { RimeOutput() }
        func replaceInput(_ input: String) -> RimeOutput { RimeOutput() }
        func selectSchema(_ schemaID: String) -> Bool { false }
        func setOption(_ name: String, value: Bool) -> RimeOptionResult { .confirmed(value) }
        func getOption(_ name: String) -> RimeOptionResult { .confirmed(false) }
        func resetSession() {}
        func recoverSession() {}
        func suspendForVisibilityChange() {}
        func resumeAfterVisibilityChange() {}
        var runtimeSelection: RimeRuntimeSelection? { nil }
        var realizedSchemaMismatchSummary: RimeSchemaMismatch? { nil }
        var diagnosticSessionSnapshot: RimeSessionDiagnosticSnapshot? { nil }
        var onRuntimeSelectionChanged: ((RimeRuntimeSelection) -> Void)? {
            get { nil }
            set { _ = newValue }
        }
        func isComposing() -> Bool { false }
        func pageUp() -> RimeOutput { RimeOutput() }
        func pageDown() -> RimeOutput { RimeOutput() }
    }

    private struct ProbeFactory: ThreadAffineRimeEngineBootstrap {
        let engine: TimingProbeEngine

        func makeEngineOnOwnerThread() -> any RimeEngine { engine }
    }

    func testThreadAffineBridgeExposesStartupDurationsAndProcessKeyStages() async {
        let probe = TimingProbeEngine()
        let coordinator = ThreadAffineRimeSessionCoordinator(
            bootstrap: AnyThreadAffineRimeEngineBootstrap(ProbeFactory(engine: probe)),
            fixtureID: "REL-106-R2-TIMING"
        )
        let bridge = ThreadAffineRimeEngineBridge(coordinator: coordinator)

        for _ in 0..<40 where !bridge.isOwnerReady {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(bridge.isOwnerReady, "owner must finish engine construction")

        // Startup phases captured on the owner thread before isOwnerReady flips.
        let durations = bridge.firstKeyStartupPhaseDurations
        XCTAssertEqual(durations?.setupMs, 4)
        XCTAssertEqual(durations?.initializeMs, 7)
        XCTAssertEqual(durations?.sessionMs, 9)
        XCTAssertEqual(durations?.schemaMs, 2)
        XCTAssertEqual(probe.armCount, 1, "owner arms capture once at startup")

        // The first processed key carries the stage durations to the bridge.
        _ = bridge.processKey("n")
        let stages = bridge.takeFirstKeyProcessKeyStages()
        XCTAssertEqual(stages?.processKeyMs, 11)
        XCTAssertEqual(stages?.outputCollectMs, 3)
        coordinator.shutdown()
    }
}
