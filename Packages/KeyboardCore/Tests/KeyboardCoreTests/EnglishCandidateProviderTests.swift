import CryptoKit
import XCTest

@testable import KeyboardCore

final class EnglishCandidateProviderTests: XCTestCase {
    private func makeProvider(
        _ words: [String],
        sourceVersion: String = "test-1"
    ) -> BundledEnglishCandidateProvider {
        BundledEnglishCandidateProvider(words: words, sourceVersion: sourceVersion)
    }

    /// Builds a resource payload in the pinned v2 shape so ranking behaviour is
    /// exercised through the real decoder, not a test-only back door.
    private func makeResourceData(
        tierA: [(word: String, band: Int, rank: Int)],
        tierB: [String] = [],
        version: Int = BundledEnglishCandidateProvider.resourceVersion,
        contentVersion: String = BundledEnglishCandidateProvider.contentVersion,
        tierABoundary: Int? = nil
    ) throws -> Data {
        var bytes: [UInt8] = []
        for entry in tierA {
            let key = UInt16(entry.band * 32_768 + entry.rank)
            bytes.append(UInt8(key & 0xFF))
            bytes.append(UInt8(key >> 8))
        }

        let payload: [String: Any] = [
            "version": version,
            "contentVersion": contentVersion,
            "tierABoundary": tierABoundary ?? tierA.count,
            "tierARankKeys": Data(bytes).base64EncodedString(),
            "words": tierA.map(\.word) + tierB,
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    // MARK: - Prefix generation

    func testPrefixCandidatesMatchPrefixAndHonorLimit() {
        let provider = makeProvider(["apple", "application", "apply", "banana", "app"])

        XCTAssertEqual(
            provider.candidates(for: "app", limit: 8),
            ["app", "apple", "application", "apply"]
        )
        XCTAssertEqual(provider.candidates(for: "app", limit: 2), ["app", "apple"])
        XCTAssertEqual(provider.candidates(for: "b", limit: 8), ["banana"])
        XCTAssertEqual(provider.candidates(for: "z", limit: 8), [])
    }

    func testPrefixLookupIsCaseInsensitiveAndRejectsEmptyPrefix() {
        let provider = makeProvider(["apple", "banana"])

        XCTAssertEqual(provider.candidates(for: "AP", limit: 8), ["apple"])
        XCTAssertEqual(provider.candidates(for: "", limit: 8), [])
        XCTAssertEqual(provider.candidates(for: "  ", limit: 8), [])
    }

    func testDeduplicatesWords() {
        let provider = makeProvider(["apple", "apple", "apply"])

        XCTAssertEqual(provider.candidates(for: "ap", limit: 8), ["apple", "apply"])
    }

    func testRepeatedQueriesAreStablePureMemoryLookups() {
        let provider = makeProvider(["hello", "help", "helm", "world"])

        let first = provider.candidates(for: "he", limit: 8)
        for _ in 0..<1_000 {
            XCTAssertEqual(provider.candidates(for: "he", limit: 8), first)
        }
        XCTAssertEqual(first, ["hello", "helm", "help"])
    }

    // MARK: - Ranking by band and frequency

    func testFrequencyRankBeatsAlphabeticalOrderWithinOnePrefix() throws {
        let data = try makeResourceData(tierA: [
            (word: "wobbly", band: 0, rank: 9_000),
            (word: "woden", band: 0, rank: 8_000),
            (word: "woke", band: 0, rank: 7_000),
            (word: "wolf", band: 0, rank: 500),
            (word: "woman", band: 0, rank: 400),
        ])
        let provider = try XCTUnwrap(
            BundledEnglishCandidateProvider.provider(fromResourceData: data)
        )

        XCTAssertEqual(
            provider.candidates(for: "wo", limit: 8),
            ["woman", "wolf", "woke", "woden", "wobbly"]
        )
        XCTAssertEqual(provider.candidates(for: "wo", limit: 2), ["woman", "wolf"])
    }

    func testCommonerBandOutranksRarerBandEvenAtWorseFrequency() throws {
        let data = try makeResourceData(tierA: [
            (word: "thanatos", band: 1, rank: 10),
            (word: "thank", band: 0, rank: 20_000),
            (word: "the", band: 0, rank: 3),
        ])
        let provider = try XCTUnwrap(
            BundledEnglishCandidateProvider.provider(fromResourceData: data)
        )

        XCTAssertEqual(provider.candidates(for: "th", limit: 8), ["the", "thank", "thanatos"])
    }

    func testEqualRankFallsBackToAlphabeticalAndTierBStaysLast() throws {
        let data = try makeResourceData(
            tierA: [
                (word: "apply", band: 0, rank: 40),
                (word: "apple", band: 0, rank: 40),
                (word: "appetite", band: 0, rank: 40),
            ],
            tierB: ["apex", "apron"]
        )
        let provider = try XCTUnwrap(
            BundledEnglishCandidateProvider.provider(fromResourceData: data)
        )

        XCTAssertEqual(
            provider.candidates(for: "ap", limit: 8),
            ["appetite", "apple", "apply", "apex", "apron"]
        )
        XCTAssertEqual(provider.candidates(for: "ap", limit: 4), ["appetite", "apple", "apply", "apex"])
    }

    func testGenerousLimitReturnsEveryMatchWithoutOverAllocating() {
        let provider = BundledEnglishCandidateProvider.shared

        // An unbounded limit must stay a plain "return everything" request: the
        // result is longer than the UI cap and its head is still the top 8.
        let unbounded = provider.candidates(for: "wo", limit: Int.max)
        XCTAssertGreaterThan(unbounded.count, EnglishCandidateState.maximumSuggestionCount)
        XCTAssertEqual(
            Array(unbounded.prefix(EnglishCandidateState.maximumSuggestionCount)),
            provider.candidates(for: "wo")
        )
        XCTAssertEqual(Set(unbounded).count, unbounded.count)
    }

    func testUnrankedWordsFromTheLenientConstructorKeepAlphabeticalOrder() {
        let provider = makeProvider(["zzz", "aaa", "mmm"])

        XCTAssertEqual(provider.candidates(for: "", limit: 8), [])
        XCTAssertEqual(provider.candidates(for: "m", limit: 8), ["mmm"])
        XCTAssertEqual(provider.candidates(for: "z", limit: 8), ["zzz"])
    }

    // MARK: - Case alignment

    func testCaseAlignmentFollowsTypedPrefix() {
        XCTAssertEqual(EnglishCandidateCase.aligned(prefix: "ap", word: "apple"), "apple")
        XCTAssertEqual(EnglishCandidateCase.aligned(prefix: "Ap", word: "apple"), "Apple")
        XCTAssertEqual(EnglishCandidateCase.aligned(prefix: "AP", word: "apple"), "APPLE")
        XCTAssertEqual(EnglishCandidateCase.aligned(prefix: "APP", word: "apple"), "APPLE")
        XCTAssertEqual(EnglishCandidateCase.aligned(prefix: "", word: "apple"), "apple")
        // Non-letter prefixes never rewrite the stored word.
        XCTAssertEqual(EnglishCandidateCase.aligned(prefix: "1a", word: "apple"), "apple")
    }

    func testCaseAlignmentAppliesToRankedBundledCandidates() {
        let provider = BundledEnglishCandidateProvider.shared

        XCTAssertEqual(
            provider.candidates(for: "wor", limit: 3).map {
                EnglishCandidateCase.aligned(prefix: "WOR", word: $0)
            },
            ["WORK", "WORLD", "WORRY"]
        )
    }

    // MARK: - Validation

    func testStrictValidationRejectsOversizeInvalidAndDuplicateWords() {
        XCTAssertThrowsError(
            try BundledEnglishCandidateProvider(
                validating: Array(
                    repeating: "word",
                    count: EnglishWordlistValidator.maximumEntryCount + 1
                )))

        XCTAssertThrowsError(try BundledEnglishCandidateProvider(validating: ["ok", "has space"]))
        XCTAssertThrowsError(try BundledEnglishCandidateProvider(validating: ["ok", "UPPER"]))
        XCTAssertThrowsError(try BundledEnglishCandidateProvider(validating: ["ok", "café"]))
        XCTAssertThrowsError(try BundledEnglishCandidateProvider(validating: ["ok", "a"]))
        XCTAssertThrowsError(
            try BundledEnglishCandidateProvider(validating: [
                "ok",
                String(repeating: "x", count: EnglishWordlistValidator.maximumWordLength + 1),
            ]))
        XCTAssertThrowsError(try BundledEnglishCandidateProvider(validating: ["ok", "ok"]))
    }

    func testStrictValidationAcceptsBoundedWordlist() throws {
        let provider = try BundledEnglishCandidateProvider(validating: ["apple", "apply"])

        XCTAssertEqual(provider.candidates(for: "ap", limit: 8), ["apple", "apply"])
        XCTAssertFalse(provider.sourceVersion.isEmpty)
    }

    func testRankKeyDecodingRejectsOutOfRangeBoundaryAndLengthMismatch() {
        // Little-endian [0x0000, 0x8000] → (band 0, rank 0), (band 1, rank 0).
        let twoKeys = Data([0x00, 0x00, 0x00, 0x80]).base64EncodedString()

        XCTAssertThrowsError(
            try BundledEnglishCandidateProvider.rankKeys(
                fromBase64: twoKeys,
                tierABoundary: 3,
                wordCount: 2
            )
        ) { error in
            XCTAssertEqual(
                error as? EnglishWordlistValidationError,
                .invalidTierABoundary(3)
            )
        }
        XCTAssertThrowsError(
            try BundledEnglishCandidateProvider.rankKeys(
                fromBase64: twoKeys,
                tierABoundary: 1,
                wordCount: 2
            )
        ) { error in
            XCTAssertEqual(error as? EnglishWordlistValidationError, .invalidRankKeys)
        }
        XCTAssertThrowsError(
            try BundledEnglishCandidateProvider.rankKeys(
                fromBase64: "not base64 !!",
                tierABoundary: 2,
                wordCount: 2
            )
        ) { error in
            XCTAssertEqual(error as? EnglishWordlistValidationError, .invalidRankKeys)
        }
        XCTAssertEqual(
            try? BundledEnglishCandidateProvider.rankKeys(
                fromBase64: twoKeys,
                tierABoundary: 2,
                wordCount: 2
            ),
            [
                BundledEnglishCandidateProvider.RankingKey(band: 0, rank: 0),
                BundledEnglishCandidateProvider.RankingKey(band: 1, rank: 0),
            ]
        )
    }

    // MARK: - Resource loader contract

    func testResourceLoaderRejectsWrongVersionOversizeAndInvalidEntries() throws {
        let valid = try makeResourceData(tierA: [(word: "apple", band: 0, rank: 1)])

        XCTAssertNil(
            BundledEnglishCandidateProvider.provider(
                fromResourceData: try makeResourceData(
                    tierA: [(word: "apple", band: 0, rank: 1)],
                    version: 1
                )))
        XCTAssertNil(
            BundledEnglishCandidateProvider.provider(
                fromResourceData: try makeResourceData(
                    tierA: [(word: "apple", band: 0, rank: 1)],
                    contentVersion: "1.0.0"
                )))
        XCTAssertNil(
            BundledEnglishCandidateProvider.provider(
                fromResourceData: try makeResourceData(
                    tierA: [(word: "apple", band: 0, rank: 1)],
                    tierABoundary: 2
                )))
        XCTAssertNotNil(BundledEnglishCandidateProvider.provider(fromResourceData: valid))

        let oversized = Data(
            repeating: 0,
            count: BundledEnglishCandidateProvider.maximumBundledResourceBytes + 1
        )
        XCTAssertNil(BundledEnglishCandidateProvider.provider(fromResourceData: oversized))

        let duplicateWords = try JSONSerialization.data(
            withJSONObject: [
                "version": BundledEnglishCandidateProvider.resourceVersion,
                "contentVersion": BundledEnglishCandidateProvider.contentVersion,
                "tierABoundary": 1,
                "tierARankKeys": Data([0, 0]).base64EncodedString(),
                "words": ["apple", "apple"],
            ] as [String: Any])
        XCTAssertNil(BundledEnglishCandidateProvider.provider(fromResourceData: duplicateWords))
    }

    // MARK: - State model

    func testCandidateStateCarriesPrefixSuggestionsAndVersion() {
        var state = EnglishCandidateState()
        XCTAssertTrue(state.isEmpty)

        state = EnglishCandidateState(prefix: "ap", suggestions: ["apple"], sourceVersion: "v1")
        XCTAssertFalse(state.isEmpty)
        XCTAssertEqual(state.prefix, "ap")
        XCTAssertEqual(state.suggestions, ["apple"])
        XCTAssertEqual(state.sourceVersion, "v1")
    }

    // MARK: - Pinned artifact hash chain

    func testBundledWordlistResourceIsPinnedAndBounded() throws {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "english_wordlist_v2", withExtension: "json")
        )
        let data = try Data(contentsOf: url)

        XCTAssertGreaterThanOrEqual(data.count, 200 * 1_024)
        XCTAssertLessThanOrEqual(data.count, BundledEnglishCandidateProvider.maximumBundledResourceBytes)

        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(
            hex,
            "2d46831061dd9abab370b489e49a7106c903ce224814c6c7c4cbc7de5f99b4b6",
            "english_wordlist_v2.json drifted; regenerate and re-pin intentionally"
        )

        let provider = try XCTUnwrap(BundledEnglishCandidateProvider.provider(fromResourceData: data))
        XCTAssertGreaterThan(provider.wordCount, 10_000)
        XCTAssertLessThanOrEqual(
            provider.wordCount,
            EnglishWordlistValidator.maximumEntryCount
        )
        XCTAssertEqual(provider.sourceVersion, "2.0.0")
        XCTAssertEqual(BundledEnglishCandidateProvider.contentVersion, "2.0.0")
        XCTAssertFalse(provider.candidates(for: "ap", limit: 8).isEmpty)
        XCTAssertFalse(provider.candidates(for: "wor", limit: 8).isEmpty)
    }

    func testSharedProviderLoadsBundledResource() {
        XCTAssertGreaterThan(BundledEnglishCandidateProvider.shared.wordCount, 10_000)
        XCTAssertEqual(
            BundledEnglishCandidateProvider.shared.sourceVersion,
            BundledEnglishCandidateProvider.contentVersion
        )
    }

    // MARK: - Golden table over the real bundled resource (frequency ranking)

    /// Each expected list is the full top-8 for that prefix against the pinned
    /// `english_wordlist_v2.json` (SCOWL band + FrequencyWords rank +
    /// alphabetical). Any drift in the resource or the ranking rule fails here.
    private static let goldenTop8: [(prefix: String, expected: [String])] = [
        ("wo", ["would", "work", "won", "world", "woman", "worry", "working", "word"]),
        ("wor", ["work", "world", "worry", "working", "word", "words", "worked", "worth"]),
        (
            "ap",
            ["appreciate", "apart", "apparently", "apologize", "appear", "appears", "approach", "apple"]
        ),
        ("app", ["appreciate", "apparently", "appear", "appears", "approach", "apple", "appeared", "apply"]),
        ("th", ["the", "that", "this", "there", "they", "think", "them", "then"]),
        ("the", ["the", "there", "they", "them", "then", "these", "their", "themselves"]),
        ("un", ["understand", "until", "under", "unless", "understood", "unit", "university", "uniform"]),
        ("co", ["come", "could", "coming", "course", "comes", "couple", "country", "company"]),
        ("be", ["be", "been", "because", "before", "better", "believe", "being", "best"]),
        ("pe", ["people", "person", "perfect", "perhaps", "peace", "personal", "perfectly", "personally"]),
        ("an", ["and", "an", "any", "anything", "another", "anyone", "anyway", "answer"]),
        ("re", ["really", "remember", "real", "ready", "rest", "read", "reason", "red"]),
        ("in", ["in", "into", "inside", "information", "instead", "interesting", "interested", "involved"]),
        ("st", ["still", "stop", "stay", "start", "stuff", "story", "stand", "started"]),
    ]

    func testGoldenTableOverBundledResource() {
        XCTAssertGreaterThanOrEqual(Self.goldenTop8.count, 12)

        let provider = BundledEnglishCandidateProvider.shared
        for entry in Self.goldenTop8 {
            XCTAssertEqual(
                provider.candidates(for: entry.prefix, limit: 8),
                entry.expected,
                "prefix \"\(entry.prefix)\" drifted from the golden top-8"
            )
            XCTAssertLessThanOrEqual(entry.expected.count, EnglishCandidateState.maximumSuggestionCount)
        }
    }

    func testRequiredCommonWordsReachTopCandidatesForShortPrefixes() {
        let provider = BundledEnglishCandidateProvider.shared

        let wo = provider.candidates(for: "wo")
        for word in ["word", "work", "world"] {
            XCTAssertTrue(wo.contains(word), "\"wo\" top 8 must include \(word), got \(wo)")
        }

        let ap = provider.candidates(for: "ap")
        XCTAssertTrue(ap.contains("apple"), "\"ap\" top 8 must include apple, got \(ap)")

        let th = provider.candidates(for: "th")
        for word in ["the", "that", "this"] {
            XCTAssertTrue(th.contains(word), "\"th\" top 8 must include \(word), got \(th)")
        }
    }

    func testBundledRankingDefeatsTheAlphabeticalDefect() {
        let provider = BundledEnglishCandidateProvider.shared

        // The v1 alphabetical resource answered "wo" with these rare words;
        // none of them may outrank the common ones now.
        let wo = provider.candidates(for: "wo")
        for rare in ["wobbly", "woden", "woke", "woken", "wolf", "wolof", "wombat"] {
            XCTAssertFalse(wo.contains(rare), "\"wo\" must not surface \(rare): \(wo)")
        }
        XCTAssertEqual(Set(wo).count, wo.count, "duplicate candidates: \(wo)")
    }
}
