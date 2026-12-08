import XCTest

@testable import KeyboardCore

/// PREDICT-PHASE2-001: composite merge semantics.
final class CompositeContinuationSuggestionProviderTests: XCTestCase {

    private struct StaticProvider: ContinuationSuggestionProviding {
        let values: [String]
        func suggestions(for context: String, limit: Int = 8) -> [String] {
            Array(values.prefix(max(0, limit)))
        }
    }

    func testConcatenatesProvidersInPriorityOrder() {
        let provider = CompositeContinuationSuggestionProvider([
            StaticProvider(values: ["甲", "乙"]),
            StaticProvider(values: ["丙"]),
        ])
        XCTAssertEqual(provider.suggestions(for: "上下文", limit: 8), ["甲", "乙", "丙"])
    }

    func testDeduplicatesKeepingFirstOccurrence() {
        let provider = CompositeContinuationSuggestionProvider([
            StaticProvider(values: ["甲", "乙"]),
            StaticProvider(values: ["乙", "丙", "甲"]),
        ])
        XCTAssertEqual(provider.suggestions(for: "上下文", limit: 8), ["甲", "乙", "丙"])
    }

    func testTruncatesToLimitAcrossProviders() {
        let provider = CompositeContinuationSuggestionProvider([
            StaticProvider(values: ["1", "2", "3"]),
            StaticProvider(values: ["4", "5", "6"]),
        ])
        XCTAssertEqual(provider.suggestions(for: "上下文", limit: 4), ["1", "2", "3", "4"])
        XCTAssertEqual(provider.suggestions(for: "上下文", limit: 0), [])
    }

    func testAllProvidersEmptyYieldsEmpty() {
        let provider = CompositeContinuationSuggestionProvider([
            StaticProvider(values: []), StaticProvider(values: []),
        ])
        XCTAssertEqual(provider.suggestions(for: "上下文", limit: 8), [])
    }

    func testSkipsEmptySuggestionStrings() {
        let provider = CompositeContinuationSuggestionProvider([
            StaticProvider(values: ["", "甲"]),
            StaticProvider(values: ["", "乙"]),
        ])
        XCTAssertEqual(provider.suggestions(for: "上下文", limit: 8), ["甲", "乙"])
    }
}
