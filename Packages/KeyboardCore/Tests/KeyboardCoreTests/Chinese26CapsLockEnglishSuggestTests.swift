import XCTest

@testable import KeyboardCore

/// PB-007-CAPSLOCK-EN-FIX-001: Chinese 26-key Caps Lock feeds the existing
/// English prefix candidates instead of RIME.
///
/// Contract under test (research-r1 §4): letters typed under Caps Lock stay on
/// the English passthrough path, so no key reaches the RIME engine; the
/// suggestion list is case-aligned with the typed uppercase prefix; leaving
/// Caps Lock or typing a non-letter clears it; T9 and `.singleUse` are
/// untouched.
@MainActor
final class Chinese26CapsLockEnglishSuggestTests: XCTestCase {
    private func makeController(
        autospace: Bool = false
    ) -> (KeyboardController, FakeTextInputClient, FakeRimeEngine) {
        let client = FakeTextInputClient()
        let engine = FakeRimeEngine()
        let provider = BundledEnglishCandidateProvider(
            words: ["apple", "app", "apply", "application"],
            sourceVersion: "caps-1"
        )
        var state = KeyboardState(inputMode: .chinese)
        state.currentPage = .letters
        state.shiftState = .capsLock
        let controller = KeyboardController(state: state, englishCandidateProvider: provider)
        controller.textClient = client
        controller.rimeEngine = engine
        controller.englishCandidateAutospaceEnabled = autospace
        controller.documentContextBeforeInput = { [client] in
            String(client.text.prefix(client.cursorOffset))
        }
        controller.documentContextAfterInput = { nil }
        return (controller, client, engine)
    }

    private func type(_ controller: KeyboardController, _ keys: String) {
        for key in keys.map(String.init) {
            _ = controller.handle(.insertKey(key))
        }
    }

    // MARK: - Passthrough produces uppercase-aligned suggestions

    func testCapsLockLettersProduceUppercaseEnglishSuggestions() {
        let (controller, client, engine) = makeController()

        type(controller, "ap")

        XCTAssertEqual(client.text, "AP", "letters still go straight to the host")
        XCTAssertEqual(controller.state.englishCandidate.prefix, "AP")
        XCTAssertFalse(
            controller.state.englishCandidate.suggestions.isEmpty,
            "Caps Lock must offer English suggestions in Chinese 26-key mode")
        XCTAssertTrue(
            controller.state.englishCandidate.suggestions.contains("APPLE"),
            "known words must appear, case-aligned")
        XCTAssertTrue(
            controller.state.englishCandidate.suggestions.allSatisfy {
                $0.hasPrefix("AP")
            },
            "suggestions must be aligned with the typed uppercase prefix")
        XCTAssertEqual(engine.processKeyCallCount, 0, "no letter may reach RIME")
    }

    // MARK: - Commit replaces the typed prefix atomically

    func testCommittingSuggestionReplacesUppercasePrefix() throws {
        let (controller, client, engine) = makeController()
        type(controller, "ap")

        let suggestion = try XCTUnwrap(controller.state.englishCandidate.suggestions.first)
        _ = controller.commitEnglishCandidate(suggestion)

        XCTAssertEqual(client.text, suggestion)
        XCTAssertEqual(client.deletedCount, 2, "the typed AP is deleted back")
        XCTAssertTrue(controller.state.englishCandidate.suggestions.isEmpty)
        XCTAssertNil(controller.state.lastRimeOutput, "no Chinese candidates involved")
        XCTAssertEqual(engine.processKeyCallCount, 0)
    }

    // MARK: - Delete shrinks the prefix

    func testDeleteShrinksThePrefix() {
        let (controller, client, _) = makeController()
        type(controller, "ap")

        _ = controller.dropLastEnglishPrefixCharacter()

        XCTAssertEqual(controller.state.englishCandidate.prefix, "A")
        XCTAssertEqual(client.text, "AP", "delete only edits the prefix buffer here")
    }

    // MARK: - Non-letter keys clear the prefix

    func testSpaceReturnAndPunctuationClearThePrefix() {
        for key in [" ", "\n", ",", "."] {
            let (controller, _, _) = makeController()
            type(controller, "ap")
            XCTAssertFalse(controller.state.englishCandidate.prefix.isEmpty)

            _ = controller.handle(.insertKey(key))

            XCTAssertTrue(
                controller.state.englishCandidate.prefix.isEmpty,
                "key \(key.debugDescription) must end the English word")
            XCTAssertTrue(controller.state.englishCandidate.suggestions.isEmpty)
        }
    }

    // MARK: - Leaving Caps Lock clears suggestions

    func testUnlockingCapsLockClearsSuggestions() {
        let (controller, _, _) = makeController()
        type(controller, "ap")
        XCTAssertFalse(controller.state.englishCandidate.suggestions.isEmpty)

        _ = controller.handleToggleShift()

        XCTAssertEqual(controller.state.shiftState, .off)
        XCTAssertTrue(controller.state.englishCandidate.suggestions.isEmpty)
    }

    func testResetShiftStateClearsSuggestions() {
        let (controller, _, _) = makeController()
        type(controller, "ap")

        _ = controller.resetShiftState()

        XCTAssertTrue(controller.state.englishCandidate.suggestions.isEmpty)
    }

    // MARK: - T9 and singleUse are unchanged

    func testChinese9CapsLockDoesNotUseEnglishPassthrough() {
        let (controller, _, _) = makeController()
        controller.state.currentPage = .numbers

        _ = controller.handle(.insertKey("1"))

        XCTAssertTrue(
            controller.state.englishCandidate.prefix.isEmpty,
            "T9 keys never feed the English prefix")
    }

    func testSingleUseShiftStillGoesThroughRime() {
        let (controller, _, engine) = makeController()
        controller.state.shiftState = .singleUse

        _ = controller.handle(.insertKey("a"))

        XCTAssertTrue(
            controller.state.englishCandidate.prefix.isEmpty,
            "singleUse must keep the existing Chinese composition path")
        XCTAssertGreaterThan(
            engine.processKeyCallCount, 0,
            "singleUse letters are still RIME input")
    }
}
