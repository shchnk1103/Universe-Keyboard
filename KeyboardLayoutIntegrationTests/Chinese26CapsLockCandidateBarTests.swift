import KeyboardCore
import XCTest

@testable import KeyboardCore

/// PB-007-CAPSLOCK-EN-FIX-001: the candidate bar shows Caps Lock English
/// suggestions in Chinese 26-key mode, before any Chinese continuation.
/// CandidateBarDataSource is an app-target type, so this lives with the other
/// candidate-bar integration tests.
nonisolated final class Chinese26CapsLockCandidateBarTests: XCTestCase {
    @MainActor
    private func makeController() -> KeyboardController {
        let provider = BundledEnglishCandidateProvider(
            words: ["apple", "app", "apply"],
            sourceVersion: "caps-bar-1"
        )
        var state = KeyboardState(inputMode: .chinese)
        state.currentPage = .letters
        state.shiftState = .capsLock
        let controller = KeyboardController(state: state, englishCandidateProvider: provider)
        controller.textClient = FakeTextInputClient()
        controller.state.continuation = ContinuationState(
            context: "吃了",
            suggestions: ["吗", "饭"]
        )
        return controller
    }

    @MainActor
    func testCapsLockEnglishSuggestionsLeadTheChineseCandidateBar() {
        let controller = makeController()
        for key in ["a", "p"] {
            _ = controller.handle(.insertKey(key))
        }

        let items = CandidateBarDataSource.candidateItems(from: controller)

        XCTAssertFalse(items.isEmpty)
        XCTAssertTrue(
            items.allSatisfy { $0.kind == .englishCandidate },
            "passthrough suggestions replace the Chinese continuation")
        XCTAssertTrue(items.map(\.title).contains("APPLE"))
        XCTAssertFalse(items.contains { $0.title == "吗" || $0.title == "饭" })
    }

    @MainActor
    func testUnlockingCapsLockDropsThePassthroughItems() {
        let controller = makeController()
        for key in ["a", "p"] {
            _ = controller.handle(.insertKey(key))
        }
        XCTAssertFalse(CandidateBarDataSource.candidateItems(from: controller).isEmpty)

        _ = controller.handleToggleShift()

        let items = CandidateBarDataSource.candidateItems(from: controller)
        XCTAssertFalse(
            items.contains { $0.kind == .englishCandidate },
            "no English passthrough items once Caps Lock is released")
    }
}
