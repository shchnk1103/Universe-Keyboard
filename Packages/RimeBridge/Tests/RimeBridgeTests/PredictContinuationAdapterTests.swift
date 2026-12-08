import XCTest

@testable import KeyboardCore
@testable import RimeBridge

/// PREDICT-PHASE2-001: the adapter's suffix walk, composition fallback and
/// lifecycle. Uses the same 5,492-byte `predict-fixture.db` as the reader tests.
final class PredictContinuationAdapterTests: XCTestCase {

    private enum Fixture {
        static var directory: URL {
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("Fixtures")
        }
        static var database: String { directory.appendingPathComponent("predict-fixture.db").path }
        static var missing: String { directory.appendingPathComponent("absent.db").path }
    }

    private struct StaticProvider: ContinuationSuggestionProviding {
        let values: [String]
        func suggestions(for context: String, limit: Int = 8) -> [String] {
            Array(values.prefix(max(0, limit)))
        }
    }

    func testLongestSuffixWins() {
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database])
        // "我键盘": 3-char suffix misses, 2-char "键盘" hits.
        XCTAssertEqual(provider.suggestions(for: "我键盘", limit: 8), ["布局"])
        // "我苹果电": 4 and 3 miss, 3-char "苹果电" hits.
        XCTAssertEqual(provider.suggestions(for: "我苹果电", limit: 8), ["脑"])
    }

    func testExactKeyMissFallsThroughToJSONProvider() {
        let predict = PredictContinuationProvider(databasePaths: [Fixture.database])
        let composite = CompositeContinuationSuggestionProvider([
            predict, StaticProvider(values: ["甲", "乙"]),
        ])
        // "XYZ" has no predict entry at any suffix length.
        XCTAssertEqual(composite.suggestions(for: "XYZ", limit: 8), ["甲", "乙"])
    }

    func testCompositeDeduplicatesAndCapsAtEight() {
        let predict = PredictContinuationProvider(databasePaths: [Fixture.database])
        let json = StaticProvider(values: ["布局", "一", "二", "三", "四", "五", "六", "七", "八"])
        let composite = CompositeContinuationSuggestionProvider([predict, json])
        let merged = composite.suggestions(for: "键盘", limit: 8)
        XCTAssertEqual(merged.first, "布局")
        XCTAssertEqual(Set(merged).count, merged.count, "no duplicate across providers")
        XCTAssertLessThanOrEqual(merged.count, 8)
    }

    func testInitDoesNoIOAndMissingFileIsEmptyNotAnError() {
        // Init only stores strings; the first lookup returns empty for a
        // missing database instead of raising or crashing.
        let provider = PredictContinuationProvider(databasePaths: [Fixture.missing])
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), [])
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), [])
    }

    func testCloseThenLookupReopensLazily() {
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database])
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), ["布局"])
        provider.close()
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), ["布局"])
    }

    func testFirstReadablePathWins() {
        let provider = PredictContinuationProvider(databasePaths: [
            Fixture.missing, Fixture.database,
        ])
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), ["布局"])
    }

    func testHundredConcurrentLookupsNeverTear() {
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database])
        let expected = ["布局"]
        DispatchQueue.concurrentPerform(iterations: 100) { _ in
            XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), expected)
        }
        provider.close()
    }
}
