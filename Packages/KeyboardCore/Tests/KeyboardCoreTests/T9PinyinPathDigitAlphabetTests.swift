import XCTest

@testable import KeyboardCore

/// BUG-106-T9-SELECT-PINYIN-FIX-001: digit-identity fallback for schemas that
/// only accept T9 digit spellings (xlit A-Z/2-9). The letter spelling stays
/// the primary replacement; these helpers must map and gate it safely.
@MainActor
final class T9PinyinPathDigitAlphabetTests: XCTestCase {
    func testDigitIdentityMapsLettersToKeypadDigits() {
        XCTAssertEqual(T9PinyinPathExtractor.digitIdentity(forLetters: "ji"), "54")
        XCTAssertEqual(T9PinyinPathExtractor.digitIdentity(forLetters: "wanxiang"), "92694264")
        XCTAssertEqual(T9PinyinPathExtractor.digitIdentity(forLetters: "WWW"), "999")
    }

    func testDigitIdentityRejectsNonLetters() {
        XCTAssertNil(T9PinyinPathExtractor.digitIdentity(forLetters: ""))
        XCTAssertNil(T9PinyinPathExtractor.digitIdentity(forLetters: "ji4"))
        XCTAssertNil(T9PinyinPathExtractor.digitIdentity(forLetters: "ji'hao"))
        XCTAssertNil(T9PinyinPathExtractor.digitIdentity(forLetters: "拼音"))
    }

    func testDigitReplacementRewritesLettersAndKeepsTailDigits() {
        let ji = T9PinyinPath(displayText: "ji", replacementRawInput: "ji")
        XCTAssertEqual(
            T9PinyinPathExtractor.digitReplacement(for: ji, sourceRaw: "54"),
            "54"
        )

        let qiuTail = T9PinyinPath(displayText: "qiu", replacementRawInput: "qiu'53")
        XCTAssertEqual(
            T9PinyinPathExtractor.digitReplacement(for: qiuTail, sourceRaw: "748'53"),
            "748'53"
        )
    }

    func testDigitReplacementRejectsIncompatiblePathsAndMissingSource() {
        let ni = T9PinyinPath(displayText: "ni", replacementRawInput: "ni")
        XCTAssertNil(T9PinyinPathExtractor.digitReplacement(for: ni, sourceRaw: nil))
        XCTAssertNil(T9PinyinPathExtractor.digitReplacement(for: ni, sourceRaw: ""))
        // Group mismatch: "ni" cannot sit on a "2" slot.
        XCTAssertNil(T9PinyinPathExtractor.digitReplacement(for: ni, sourceRaw: "2"))
    }

    /// End-to-end: a digit-only engine (no entry for the letter spelling)
    /// must still apply the path through the digit retry instead of silently
    /// rolling back.
    func testSelectPathFallsBackToDigitIdentityOnDigitOnlyEngine() throws {
        let engine = FakeRimeEngine(
            dictionary: [
                "54": ["及", "几"]
            ],
            comments: [
                "54": ["ji"]
            ]
        )
        engine.appendDigitsToComposition = true
        engine.seedRuntimeSelection(
            RimeRuntimeSelection(
                baseSchemaID: "wanxiang",
                layoutStyle: .nineKey,
                t9ReadinessMatched: true
            )
        )
        let controller = makeController(engine: engine)
        controller.textClient = FakeTextInputClient()
        for digit in ["5", "4"] {
            _ = controller.handle(.insertKey(digit))
        }

        let ji = try XCTUnwrap(
            controller.state.t9PinyinPathState.compactPaths.first { $0.displayText == "ji" }
        )
        let effects = controller.handle(.selectT9PinyinPath(ji))

        XCTAssertTrue(effects.contains(.compositionChanged))
        XCTAssertEqual(engine.replaceInputArguments, ["ji", "54"])
        XCTAssertEqual(engine.sessionComposition, "54")
        XCTAssertEqual(controller.state.lastRimeOutput?.candidates.first?.text, "及")
    }

    private func makeController(engine: FakeRimeEngine) -> KeyboardController {
        let controller = KeyboardController()
        controller.rimeEngine = engine
        controller.usesT9InputSemantics = true
        return controller
    }
}
