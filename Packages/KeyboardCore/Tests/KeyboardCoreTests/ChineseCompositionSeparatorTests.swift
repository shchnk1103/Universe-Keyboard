import XCTest

@testable import KeyboardCore

/// BUG-106-26KEY-APOSTROPHE-FIX-001: every spelling of the pinyin syllable
/// separator (`U+2018`, `U+2019`, ASCII `'`) must continue an active Chinese
/// composition instead of committing the first candidate and appending the
/// quote. The dictionary deliberately contains `xi`, so a wrong branch would
/// visibly commit `西`.
@MainActor
final class ChineseCompositionSeparatorTests: XCTestCase {

    /// `xi` has a first candidate, so committing it is detectable.
    private static let separatorDictionary: [String: [String]] = ["xi": ["西", "希"]]

    private struct Harness {
        let controller: KeyboardController
        let client: FakeTextInputClient
        let engine: FakeRimeEngine
    }

    private func makeHarness(useResponsiveGate: Bool = false) -> Harness {
        let client = FakeTextInputClient()
        let engine = FakeRimeEngine(dictionary: Self.separatorDictionary)
        let controller = KeyboardController()
        controller.textClient = client
        controller.rimeEngine = engine
        if useResponsiveGate {
            controller.isResponsiveRimePipelineEnabled = true
            controller.rebuildResponsiveRimeCoordinatorIfNeeded()
        }
        return Harness(controller: controller, client: client, engine: engine)
    }

    /// Types `xi`, optionally switches to the symbol page, then presses the
    /// separator and asserts the host stays in marked pinyin composition.
    private func assertSeparatorKeepsComposition(
        _ separator: String,
        fromSymbolPage: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let harness = makeHarness()
        let controller = harness.controller
        let client = harness.client
        let engine = harness.engine
        let kind = KeyboardController.chineseCompositionSeparatorKind(separator)

        _ = controller.handle(.insertKey("x"))
        _ = controller.handle(.insertKey("i"))
        if fromSymbolPage {
            _ = controller.handle(.togglePage)
            XCTAssertEqual(controller.state.currentPage, .numbers, file: file, line: line)
        }

        let effects = controller.handle(.insertKey(separator))

        XCTAssertEqual(client.text, "xi'", "\(kind) must keep the marked preedit", file: file, line: line)
        XCTAssertEqual(client.markedText, "xi'", file: file, line: line)
        XCTAssertEqual(controller.state.currentComposition, "xi'", file: file, line: line)
        XCTAssertEqual(controller.state.lastRimeOutput?.rawInput, "xi'", file: file, line: line)
        XCTAssertEqual(
            controller.state.lastRimeOutput?.composition?.preeditText,
            "xi'",
            file: file,
            line: line
        )
        XCTAssertNil(
            controller.state.lastRimeOutput?.committedText,
            "\(kind) must not commit a candidate",
            file: file,
            line: line
        )
        XCTAssertFalse(
            client.markedTextHistory.contains { $0.contains("西") },
            "no hanzi may reach the host while the separator is pressed",
            file: file,
            line: line
        )
        XCTAssertEqual(
            client.text.filter(\.isLetter),
            "xi",
            "\(kind) must not add a letter",
            file: file,
            line: line
        )
        XCTAssertEqual(engine.sessionComposition, "xi'", file: file, line: line)
        XCTAssertTrue(engine.isComposing(), file: file, line: line)
        XCTAssertTrue(effects.contains(.compositionChanged), file: file, line: line)
        XCTAssertEqual(controller.state.currentPage, .letters, file: file, line: line)
        XCTAssertEqual(
            effects.contains(.pageChanged),
            fromSymbolPage,
            "only a symbol-page separator returns to letters",
            file: file,
            line: line
        )
    }

    // MARK: - Symbol page

    func testU2018SeparatorOnSymbolPageKeepsChineseComposition() {
        assertSeparatorKeepsComposition("‘", fromSymbolPage: true)
    }

    func testU2019SeparatorOnSymbolPageKeepsChineseComposition() {
        assertSeparatorKeepsComposition("’", fromSymbolPage: true)
    }

    func testASCIISeparatorOnSymbolPageKeepsChineseComposition() {
        assertSeparatorKeepsComposition("'", fromSymbolPage: true)
    }

    // MARK: - Letters page

    func testU2018SeparatorOnLettersPageKeepsChineseComposition() {
        assertSeparatorKeepsComposition("‘", fromSymbolPage: false)
    }

    func testU2019SeparatorOnLettersPageKeepsChineseComposition() {
        assertSeparatorKeepsComposition("’", fromSymbolPage: false)
    }

    func testASCIISeparatorOnLettersPageKeepsChineseComposition() {
        assertSeparatorKeepsComposition("'", fromSymbolPage: false)
    }

    // MARK: - Closed separator set

    func testSeparatorPredicateIsAClosedSet() {
        let controller = KeyboardController()
        for separator in ["‘", "’", "'"] {
            XCTAssertTrue(
                controller.isChineseCompositionSeparator(separator),
                "\(KeyboardController.chineseCompositionSeparatorKind(separator)) must be a separator"
            )
        }
        for nonSeparator in ["`", "´", "＇", "′", "“", "”", "\"", ""] {
            XCTAssertFalse(
                controller.isChineseCompositionSeparator(nonSeparator),
                "separator set must stay closed"
            )
        }
    }

    /// U+2019 and ASCII `'` used to fall into the "commit first candidate and
    /// append the symbol" branch, which replaced the pinyin with `西’`.
    func testU2019SeparatorDoesNotCommitFirstCandidate() {
        let harness = makeHarness()
        _ = harness.controller.handle(.insertKey("x"))
        _ = harness.controller.handle(.insertKey("i"))

        _ = harness.controller.handle(.insertKey("’"))

        XCTAssertFalse(
            harness.client.markedTextHistory.contains { $0.contains("西") },
            "U+2019 must not flush the candidate"
        )
        XCTAssertEqual(harness.client.text, "xi'")
    }

    // MARK: - T9 preedit projection

    /// The T9 projection reveals at most one letter per explicit raw slot and
    /// must never invent a letter after a trailing separator.
    func testT9PreeditDoesNotProjectLetterAfterTrailingSeparator() {
        let predicted = T9PreeditResolver.visiblePreedit(
            rawInput: "xi'",
            candidates: [RimeCandidate(text: "西", comment: "xi'ta", globalIndex: 0)],
            highlightedIndex: 0
        )

        XCTAssertEqual(predicted.filter(\.isLetter), "xi", "no letter beyond the two explicit slots")
        XCTAssertFalse(predicted.contains("t"), "prediction must stay hidden")
    }

    func testT9PreeditKeepsSeparatorWhenCommentMatchesRaw() {
        XCTAssertEqual(
            T9PreeditResolver.visiblePreedit(
                rawInput: "xi'",
                candidates: [RimeCandidate(text: "西", comment: "xi'", globalIndex: 0)],
                highlightedIndex: 0
            ),
            "xi'"
        )
    }

    // MARK: - Async dual gate

    /// Separator then a real letter key: the deferred dual gate must deliver
    /// `x`, `i`, `'`, `t` in that order and publish `xi't`. A stray letter can
    /// only come from a real key event, never from the separator itself.
    /// Uses U+2019 — the spelling the English numbers/symbols page emits — so
    /// this also guards the separator normalization under the async gate.
    func testAsyncGateKeepsOrderedRawWhenSeparatorIsFollowedByRealKey() {
        let harness = makeHarness(useResponsiveGate: true)
        let controller = harness.controller
        let client = harness.client
        let engine = harness.engine
        XCTAssertNotNil(controller.responsiveRimeCoordinator)

        _ = controller.handle(.insertKey("x"))
        _ = controller.handle(.insertKey("i"))
        _ = controller.handle(.insertKey("’"))
        _ = controller.handle(.insertKey("t"))

        let settle = expectation(description: "drain")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { settle.fulfill() }
        wait(for: [settle], timeout: 1)
        controller.responsiveRimeCoordinator?.flushPending()

        XCTAssertEqual(engine.processKeyCallCount, 4, "accept must neither drop nor reorder keys")
        XCTAssertEqual(engine.sessionComposition, "xi't")
        XCTAssertEqual(controller.state.lastRimeOutput?.rawInput, "xi't")
        XCTAssertEqual(controller.state.currentComposition, "xi't")
        XCTAssertEqual(client.markedText, "xi't")
        XCTAssertEqual(client.text, "xi't")
    }
}
