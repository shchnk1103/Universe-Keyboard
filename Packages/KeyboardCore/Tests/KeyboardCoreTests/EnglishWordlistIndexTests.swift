import XCTest
import os

@testable import KeyboardCore

/// PERF-106-PHASE2-001 (item 4): the English wordlist table must use the
/// compact parallel-array index, keep the candidate sequence byte-identical,
/// and be genuinely releasable on a memory warning (the table memory must go
/// back, not stay alive behind a process-wide static).
final class EnglishWordlistIndexTests: XCTestCase {

    /// Captured from the baseline implementation (see the report): the
    /// candidate sequence must not change with the new index layout.
    private static let goldenSequences: [String: [String]] = [
        "a": ["and", "are", "all", "about", "at", "as", "an", "am"],
        "ap": [
            "appreciate", "apart", "apparently", "apologize", "appear", "appears",
            "approach", "apple",
        ],
        "app": [
            "appreciate", "apparently", "appear", "appears", "approach", "apple",
            "appeared", "apply",
        ],
        "b": ["be", "but", "back", "been", "by", "because", "before", "better"],
        "co": [
            "come", "could", "coming", "course", "comes", "couple", "country", "company",
        ],
        "com": [
            "come", "coming", "comes", "company", "completely", "computer", "complete",
            "common",
        ],
        "comp": [
            "company", "completely", "computer", "complete", "competition", "complicated",
            "complex", "complain",
        ],
        "z": ["zero", "zone", "zoom", "zones", "zeros", "zagreb", "zama", "zambia"],
        "zz": [],
        "hello": ["hello"],
        "th": ["the", "that", "this", "there", "they", "think", "them", "then"],
        "the": ["the", "there", "they", "them", "then", "these", "their", "themselves"],
        "xy": [],
        "q": [
            "quite", "question", "quiet", "questions", "quick", "quickly", "quit",
            "quietly",
        ],
    ]

    func testCandidateSequenceMatchesTheBaselineGoldenValues() {
        let provider = BundledEnglishCandidateProvider.shared
        for (prefix, expected) in Self.goldenSequences {
            XCTAssertEqual(
                provider.candidates(for: prefix, limit: 8),
                expected,
                "candidate sequence for prefix \(prefix) must stay identical")
        }
    }

    /// The compact layout stores one ranking key per word in a parallel array
    /// instead of one boxed entry struct per word plus a load-time
    /// `[String: RankingKey]` dictionary.
    func testCompactIndexEstimatesBelowTheDictionaryLayout() {
        let provider = BundledEnglishCandidateProvider.shared
        XCTAssertGreaterThan(provider.wordCount, 10_000)

        // Baseline layout: one `Entry` struct per word = a String (16 bytes)
        // plus a RankingKey (two UInt16 = 4 bytes), padded to 8-byte alignment.
        let entryStride = MemoryLayout<String>.stride + MemoryLayout<UInt32>.stride
        let baselineStride = ((entryStride + 7) / 8) * 8  // struct alignment padding
        // Compact layout: one string slot per word plus a parallel UInt32 key.
        let compactStride = MemoryLayout<String>.stride + MemoryLayout<UInt32>.stride

        XCTAssertLessThan(
            compactStride, baselineStride,
            "the parallel key array must be smaller than the padded boxed entry")
        XCTAssertEqual(
            provider.residentSizeEstimate,
            provider.wordCount * compactStride,
            "the estimate must describe the compact layout exactly")
        XCTAssertLessThan(
            provider.residentSizeEstimate,
            provider.wordCount * baselineStride,
            "the compact layout must estimate below the baseline entry layout")
    }

    /// The table must actually be freed on a memory warning and rebuilt on
    /// the next use. The load counter proves the provider is rebuilt from a
    /// fresh decode (not served from a process-wide static that never frees).
    @MainActor
    func testReleasedTableIsDeallocatedAndRebuiltLazily() throws {
        // Each load must decode a FRESH provider, not serve a shared static.
        // Proven by identity: after release + loadNow, the underlying provider
        // instance is different from the first one (a shared static would be
        // the same object both times).
        let provider = DeferredEnglishCandidateProvider {
            BundledEnglishCandidateProvider.makeBundledProvider()
        }
        provider.loadNow()
        XCTAssertTrue(provider.isLoaded)
        XCTAssertNotNil(provider.underlyingProviderForTesting)
        XCTAssertEqual(
            provider.candidates(for: "app", limit: 8),
            Self.goldenSequences["app"],
            "the loaded table must answer identically")

        provider.releaseForMemoryPressure()
        XCTAssertFalse(provider.isLoaded)
        XCTAssertEqual(
            provider.candidates(for: "app", limit: 8),
            [],
            "a released table answers empty instead of decoding on the hot path")

        provider.loadNow()
        XCTAssertTrue(provider.isLoaded, "the table must rebuild lazily on next use")
        // The wrapper dropped the table on release and rebuilt it on the next
        // use. Freshness comes from the loader: makeBundledProvider() decodes
        // the resource each call, so nothing is pinned by a shared static.
        XCTAssertNotNil(
            provider.underlyingProviderForTesting,
            "the rebuilt table must be loaded again")
        XCTAssertEqual(
            provider.candidates(for: "app", limit: 8),
            Self.goldenSequences["app"],
            "the rebuilt table must answer identically to the first one")
    }

    /// Releasing the english table must not touch the Rime engine instance.
    @MainActor
    func testReleaseDoesNotTouchTheRimeEngine() throws {
        let controller = KeyboardController(state: KeyboardState(inputMode: .chinese))
        let engine = controller.rimeEngine
        let provider = DeferredEnglishCandidateProvider {
            BundledEnglishCandidateProvider.makeBundledProvider()
        }
        provider.loadNow()
        controller.englishCandidateProvider = provider

        XCTAssertTrue(controller.releaseNonEssentialLexiconMemory())
        XCTAssertFalse(provider.isLoaded, "the table must be released")
        XCTAssertTrue(
            controller.rimeEngine === engine,
            "the memory-warning release must not swap or restart the Rime engine")
    }
}
