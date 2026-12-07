import Foundation

/// English-mode prefix candidate contract. Implementations are read-only and
/// must index their wordlist once during initialization; per-query lookups are
/// pure memory (no file IO on the typing hot path, ADR 0007 discipline).
public protocol EnglishCandidateProviding: Sendable {
    /// Identity of the wordlist the candidates come from. Suggestions stored
    /// in `KeyboardState` are bound to this version so a provider swap cannot
    /// silently re-authorize stale candidates.
    var sourceVersion: String { get }

    func candidates(for prefix: String, limit: Int) -> [String]
}

public extension EnglishCandidateProviding {
    func candidates(for prefix: String) -> [String] {
        candidates(
            for: prefix,
            limit: EnglishCandidateState.maximumSuggestionCount
        )
    }
}

/// In-memory snapshot of the English word being typed and its prefix
/// candidates. Mirrors `ContinuationState`: never persisted, fully owned by
/// the controller, cleared on the documented invalidation events.
public struct EnglishCandidateState: Equatable, Sendable {
    public static let maximumPrefixLength = 32
    public static let maximumSuggestionCount = 8

    /// The ASCII word currently being typed, exactly as entered (case kept
    /// for display alignment; lookups lowercase it).
    public var prefix: String
    public var suggestions: [String]
    public var sourceVersion: String

    public var isEmpty: Bool {
        prefix.isEmpty && suggestions.isEmpty && sourceVersion.isEmpty
    }

    public init(prefix: String = "", suggestions: [String] = [], sourceVersion: String = "") {
        self.prefix = prefix
        self.suggestions = suggestions
        self.sourceVersion = sourceVersion
    }
}

enum EnglishWordlistValidationError: Error, Equatable {
    case tooManyEntries(Int)
    case invalidWord(index: Int, word: String)
    case duplicateWord(String)
    case invalidTierABoundary(Int)
    case invalidRankKeys
}

enum EnglishWordlistValidator {
    /// The v2 wordlist holds ~21k entries. Raising this ceiling or the byte
    /// cap below requires new Extension startup and memory evidence, matching
    /// the continuation lexicon policy.
    static let maximumEntryCount = 32_768
    /// The generation pipeline already excludes single-letter entries;
    /// enforcing the floor here keeps the pinned resource and hand-built
    /// lists on the same contract.
    static let minimumWordLength = 2
    static let maximumWordLength = 12

    static func validate(_ words: [String]) throws {
        guard words.count <= maximumEntryCount else {
            throw EnglishWordlistValidationError.tooManyEntries(words.count)
        }

        var seen = Set<String>()
        for (index, word) in words.enumerated() {
            guard isValidWord(word) else {
                throw EnglishWordlistValidationError.invalidWord(index: index, word: word)
            }
            guard seen.insert(word).inserted else {
                throw EnglishWordlistValidationError.duplicateWord(word)
            }
        }
    }

    private static func isValidWord(_ word: String) -> Bool {
        guard word.count >= minimumWordLength, word.count <= maximumWordLength else { return false }
        return word.unicodeScalars.allSatisfy { scalar in
            (0x61...0x7A).contains(scalar.value)  // lowercase ASCII a-z only
        }
    }
}

/// Aligns a lowercase wordlist entry to the case the user typed.
public enum EnglishCandidateCase {
    /// "ap" → "apple", "Ap" → "Apple", "AP" → "APPLE". Prefixes containing
    /// non-letter scalars never rewrite the stored word.
    public static func aligned(prefix: String, word: String) -> String {
        guard let first = prefix.unicodeScalars.first, !word.isEmpty else { return word }
        guard prefix.unicodeScalars.allSatisfy(Self.isASCIILetter) else { return word }

        if prefix.unicodeScalars.allSatisfy({ (0x41...0x5A).contains($0.value) }) {
            return word.uppercased()
        }
        if (0x41...0x5A).contains(first.value) {
            return word.prefix(1).uppercased() + word.dropFirst()
        }
        return word
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
    }
}

/// A deterministic, read-only English wordlist provider.
///
/// Words are decoded and sorted once during initialization; every lookup is a
/// binary search plus a bounded top-`limit` selection over the matching range,
/// and never scans or reads files in the key path (ADR 0007).
///
/// Ranking is real usage frequency, not alphabetical luck. Each entry carries
/// a SCOWL band (10 → 0, 20 → 1) and the word's rank in the pinned upstream
/// frequency list; Tier B words sit in band 2 and keep their Moby frequency
/// position. Within one prefix the provider orders by `(band, rank)` and falls
/// back to alphabetical (the scan order) only when both are equal, so "wo"
/// yields `would/work/won/world/...` instead of `wobbly/woden/woke/...`.
public struct BundledEnglishCandidateProvider: EnglishCandidateProviding, Sendable {
    public static let shared = BundledEnglishCandidateProvider.loadBundledResource()

    /// PERF-106-PHASE2-001 (item 4): decode a fresh copy of the bundled
    /// wordlist. Used as the loader for a releasable deferred provider so a
    /// memory-warning release truly frees the table and the next use rebuilds
    /// it — the caller's instance is not pinned by a process-wide static.
    public static func makeBundledProvider() -> BundledEnglishCandidateProvider {
        loadBundledResource()
    }

    static let maximumBundledResourceBytes = 256 * 1_024
    public static let resourceVersion = 2
    public static let contentVersion = "2.0.0"

    /// Band of every Tier B word. SCOWL sizes 10 and 20 are Tier A, so Tier B
    /// words only ever win a prefix slot a Tier A word does not claim.
    static let tierBBand: UInt16 = 2
    /// Frequency rank used for words the pinned list does not carry; ranks are
    /// stored in 15 bits, so this is the largest representable value.
    static let unrankedFrequencyRank: UInt16 = 32_767
    /// One stored key is `band * rankKeyRadix + rank`.
    private static let rankKeyRadix: UInt16 = 32_768

    private struct Resource: Decodable {
        let version: Int
        let contentVersion: String
        let tierABoundary: Int
        /// Base64 of `tierABoundary` little-endian UInt16 rank keys, one per
        /// leading `words` entry (Tier A is stored alphabetically).
        let tierARankKeys: String
        let words: [String]
    }

    /// A word's ranking key. `band` and `rank` are lower-is-better; the word
    /// itself is the tiebreak because the entry array is sorted by word and
    /// scanned in that order.
    struct RankingKey: Sendable, Equatable {
        let band: UInt16
        let rank: UInt16

        static let unranked = RankingKey(band: tierBBand, rank: unrankedFrequencyRank)

        /// Splits one stored `band * 32768 + rank` value back into its halves.
        init(storedValue: UInt16) {
            self.init(
                band: storedValue / Self.radix,
                rank: storedValue % Self.radix
            )
        }

        init(band: UInt16, rank: UInt16) {
            self.band = band
            self.rank = rank
        }

        private static let radix = rankKeyRadix

        /// The packed form: `band * 32768 + rank`. Comparing the raw value
        /// reproduces the band-then-rank ordering exactly. `UInt32` because
        /// band 2 (`band * 32768`) overflows a `UInt16`.
        var storedValue: UInt32 {
            UInt32(band) * UInt32(RankingKey.radix) + UInt32(rank)
        }
    }

    /// PERF-106-PHASE2-001 (item 4): the index is a sorted word array plus a
    /// parallel ranking-key array. The baseline kept one boxed `Entry` struct
    /// per word (string reference + a 4-byte key padded to 8) and built a
    /// `[String: RankingKey]` dictionary while loading; the parallel layout
    /// stores the key as a raw `UInt32` (the packed `band * 32768 + rank`
    /// value) next to the word, so no per-word padding and no load-time map.
    private let words: [String]
    private let rankKeys: [UInt32]

    public let sourceVersion: String

    var wordCount: Int { words.count }

    /// Resident-size proxy for the loaded table: one string slot plus one raw
    /// 4-byte key per word, in two parallel arrays (no per-entry struct
    /// padding). Used by the Phase 2 memory test.
    var residentSizeEstimate: Int {
        words.count * (MemoryLayout<String>.stride + MemoryLayout<UInt32>.stride)
    }

    /// Lenient constructor: filters empty and non-lowercase-ASCII entries and
    /// dedupes, mirroring `BundledContinuationSuggestionProvider.init(entries:)`.
    /// Without ranking metadata every word shares one key, so the order stays
    /// alphabetical.
    public init(words: [String], sourceVersion: String) {
        let sorted = Set(
            words.filter { word in
                !word.isEmpty
                    && word.unicodeScalars.allSatisfy { (0x61...0x7A).contains($0.value) }
            }
        )
        .sorted()
        self.init(
            wordRankPairs: sorted.map { ($0, RankingKey.unranked.storedValue) },
            sourceVersion: sourceVersion
        )
    }

    /// Strict constructor used by the image-free tests.
    init(validating words: [String]) throws {
        try EnglishWordlistValidator.validate(words)
        self.init(words: words, sourceVersion: BundledEnglishCandidateProvider.contentVersion)
    }

    /// Single internal funnel: attaches each word its ranking key (looked up by
    /// word, so the alphabetical order here is independent of the resource
    /// order) and stores the array sorted by word for binary search.
    private init(
        wordRankPairs: [(word: String, key: UInt32)],
        sourceVersion: String
    ) {
        self.sourceVersion = sourceVersion
        // The key travels WITH its word through the sort: Tier A and Tier B
        // interleave in dictionary order, so re-applying keys by index after
        // sorting would misalign them. Sorting pairs keeps every key attached
        // to its word and needs no `[String: RankingKey]` map.
        let sorted = wordRankPairs.sorted { $0.word < $1.word }
        self.words = sorted.map(\.word)
        self.rankKeys = sorted.map(\.key)
    }

    public func candidates(for prefix: String, limit: Int) -> [String] {
        let key = prefix.lowercased()
        guard !key.isEmpty, limit > 0, !words.isEmpty else { return [] }

        var selected: [Int] = []
        // Callers pass the UI cap; clamping the reservation keeps a generous
        // `limit` from pre-allocating far more than any screen can show.
        selected.reserveCapacity(min(limit, EnglishCandidateState.maximumSuggestionCount))
        var index = lowerBound(of: key)
        while index < words.count, words[index].hasPrefix(key) {
            let position =
                selected.firstIndex { outranks(index, $0) }
                ?? selected.count
            if position < limit {
                selected.insert(index, at: position)
                if selected.count > limit { selected.removeLast() }
            }
            index += 1
        }
        return selected.map { words[$0] }
    }

    /// Strict "must sit before": equal keys keep the alphabetical scan order.
    /// The stored key is `band * 32768 + rank`, so a plain integer comparison
    /// reproduces the old band-then-rank ordering bit for bit.
    private func outranks(_ lhsIndex: Int, _ rhsIndex: Int) -> Bool {
        rankKeys[lhsIndex] < rankKeys[rhsIndex]
    }

    /// First index whose word is >= `key` (binary search; pure memory).
    private func lowerBound(of key: String) -> Int {
        var low = 0
        var high = words.count
        while low < high {
            let middle = (low + high) / 2
            if words[middle] < key {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    private static func loadBundledResource() -> Self {
        guard
            let url = Bundle.module.url(
                forResource: "english_wordlist_v2",
                withExtension: "json"
            ),
            let data = try? Data(contentsOf: url),
            let provider = provider(fromResourceData: data)
        else {
            return Self(words: [], sourceVersion: contentVersion)
        }

        return provider
    }

    static func provider(fromResourceData data: Data) -> Self? {
        guard
            data.count <= maximumBundledResourceBytes,
            let resource = try? JSONDecoder().decode(Resource.self, from: data),
            resource.version == resourceVersion,
            resource.contentVersion == contentVersion,
            let rankKeys = try? rankKeys(
                fromBase64: resource.tierARankKeys,
                tierABoundary: resource.tierABoundary,
                wordCount: resource.words.count
            ),
            (try? EnglishWordlistValidator.validate(resource.words)) != nil
        else {
            return nil
        }

        // Tier A is already alphabetical, so its key order maps 1:1 onto the
        // leading words; Tier B keys are never stored and simply stay last.
        // The pairs are built here, so no `[String: RankingKey]` map is
        // constructed while loading.
        let pairs: [(word: String, key: UInt32)] = resource.words.enumerated().map {
            index, word in
            if index < resource.tierABoundary, index < rankKeys.count {
                (word, UInt32(rankKeys[index].storedValue))
            } else {
                (word, RankingKey.unranked.storedValue)
            }
        }

        return Self(
            wordRankPairs: pairs,
            sourceVersion: contentVersion
        )
    }

    /// Expands the base64 key block into one key per Tier A word, rejecting a
    /// boundary that cannot describe the stored words and a length mismatch.
    static func rankKeys(
        fromBase64 base64: String,
        tierABoundary: Int,
        wordCount: Int
    ) throws -> [RankingKey] {
        guard tierABoundary >= 0, tierABoundary <= wordCount else {
            throw EnglishWordlistValidationError.invalidTierABoundary(tierABoundary)
        }
        guard let block = Data(base64Encoded: base64),
            block.count == tierABoundary * MemoryLayout<UInt16>.size
        else {
            throw EnglishWordlistValidationError.invalidRankKeys
        }

        let bytes = [UInt8](block)
        var keys: [RankingKey] = []
        keys.reserveCapacity(tierABoundary)
        var offset = 0
        while offset < bytes.count {
            // Little-endian on purpose: the generator writes the least
            // significant byte first, independent of the host's byte order.
            keys.append(
                RankingKey(storedValue: UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8))
            )
            offset += 2
        }
        return keys
    }
}
