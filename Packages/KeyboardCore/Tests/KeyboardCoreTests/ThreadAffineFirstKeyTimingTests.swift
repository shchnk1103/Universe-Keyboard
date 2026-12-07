import XCTest

@testable import KeyboardCore

// REL-106 code-r2: the thread-affine dual-gate path must expose the same
// first-key timing surface as the synchronous fallback. Red before production
// changes: `FirstKeyRimeTimingProviding` does not exist yet.
@MainActor
final class ThreadAffineFirstKeyTimingTests: XCTestCase {

    /// Test engine that forwards RimeEngine to the shared fake and supplies
    /// deterministic first-key timing values.
    private final class TimingProbeEngine: RimeEngine, FirstKeyRimeTimingProviding, @unchecked Sendable {
        private let delegate = FakeRimeEngine()
        var startupDurations: FirstKeyStartupPhaseDurations? = FirstKeyStartupPhaseDurations(
            setupMs: 4,
            initializeMs: 7,
            sessionMs: 9,
            schemaMs: 2
        )
        var stages: FirstKeyProcessKeyStages? = FirstKeyProcessKeyStages(
            processKeyMs: 11,
            outputCollectMs: 3
        )
        private(set) var armCount = 0

        var firstKeyStartupPhaseDurations: FirstKeyStartupPhaseDurations? { startupDurations }

        func armFirstKeyProcessKeyStageCapture() {
            armCount += 1
        }

        func takeFirstKeyProcessKeyStages() -> FirstKeyProcessKeyStages? {
            let current = stages
            stages = nil
            return current
        }

        func processKey(_ key: String) -> RimeOutput { delegate.processKey(key) }
        func selectCandidate(at index: Int) -> RimeOutput { delegate.selectCandidate(at: index) }
        func selectCandidate(globalIndex index: Int) -> RimeOutput {
            delegate.selectCandidate(globalIndex: index)
        }
        func candidateWindow(from globalIndex: Int, limit: Int) -> RimeCandidateWindow {
            delegate.candidateWindow(from: globalIndex, limit: limit)
        }
        func deleteBackward() -> RimeOutput { delegate.deleteBackward() }
        func replaceInput(_ input: String) -> RimeOutput { delegate.replaceInput(input) }
        func selectSchema(_ schemaID: String) -> Bool { delegate.selectSchema(schemaID) }
        func setOption(_ name: String, value: Bool) -> RimeOptionResult {
            delegate.setOption(name, value: value)
        }
        func getOption(_ name: String) -> RimeOptionResult { delegate.getOption(name) }
        func resetSession() { delegate.resetSession() }
        func recoverSession() { delegate.recoverSession() }
        func suspendForVisibilityChange() { delegate.suspendForVisibilityChange() }
        func resumeAfterVisibilityChange() { delegate.resumeAfterVisibilityChange() }
        var runtimeSelection: RimeRuntimeSelection? { delegate.runtimeSelection }
        var realizedSchemaMismatchSummary: RimeSchemaMismatch? {
            delegate.realizedSchemaMismatchSummary
        }
        var diagnosticSessionSnapshot: RimeSessionDiagnosticSnapshot? {
            delegate.diagnosticSessionSnapshot
        }
        var onRuntimeSelectionChanged: ((RimeRuntimeSelection) -> Void)? {
            get { delegate.onRuntimeSelectionChanged }
            set { delegate.onRuntimeSelectionChanged = newValue }
        }
        func isComposing() -> Bool { delegate.isComposing() }
        func pageUp() -> RimeOutput { delegate.pageUp() }
        func pageDown() -> RimeOutput { delegate.pageDown() }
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
