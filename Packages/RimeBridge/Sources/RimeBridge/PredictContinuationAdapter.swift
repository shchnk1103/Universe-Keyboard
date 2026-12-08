import Foundation
import KeyboardCore
import RimeBridgeObjC

/// PREDICT-PHASE2-001: continuation suggestions backed by a read-only
/// `predict.db`, with the bundled JSON provider as the caller's fallback.
///
/// The reader is exact-key, while `BundledContinuationSuggestionProvider` walks
/// the context suffix longest-first. This adapter reproduces that walk so
/// swapping the primary source never changes which context wins: the longest
/// suffix with a hit is returned, and its database order (weight descending) is
/// preserved.
///
/// Threading: `RimePredictDbReader` snapshots its `shared_ptr` under
/// `os_unfair_lock` and reads an immutable mmap outside it, so concurrent
/// lookups cannot tear. This adapter's own state is only the one-shot open flag
/// and the closed bit, both guarded by `NSLock`. `@unchecked Sendable` is
/// therefore a statement about the reader's contract, not a suppression.
public final class PredictContinuationProvider: ContinuationSuggestionProviding,
    @unchecked Sendable
{
    /// Longest context suffix the bundled provider considers.
    private static let maximumSuffixLength = 32

    private let databasePaths: [String]
    private let reader = RimePredictDbReader()
    private let lock = NSLock()
    private var didAttemptOpen = false
    private var isClosed = false
    private var isPermanentlyEmpty = false

    /// Paths are used in order on the first lookup. Init performs no I/O.
    public init(databasePaths: [String]) {
        self.databasePaths = databasePaths.filter { !$0.isEmpty }
    }

    public func suggestions(for context: String, limit: Int = 8) -> [String] {
        guard limit > 0 else { return [] }
        let text = String(context.suffix(Self.maximumSuffixLength))
        guard !text.isEmpty else { return [] }

        openIfNeeded()
        guard reader.isLoaded else { return [] }

        var length = text.count
        while length >= 1 {
            let key = String(text.suffix(length))
            let candidates = reader.lookupCandidates(forKey: key, limit: limit)
            if !candidates.isEmpty {
                return candidates
            }
            length -= 1
        }
        return []
    }

    /// Releases the snapshot; the next lookup reopens lazily.
    public func close() {
        lock.lock()
        isClosed = true
        lock.unlock()
        reader.close()
    }

    /// Lazily opens the first readable database. Both paths missing leaves the
    /// provider permanently empty rather than raising an error.
    private func openIfNeeded() {
        // The load runs while holding the lock: a concurrent first lookup
        // waits for the snapshot instead of observing "not loaded yet" and
        // returning a spurious empty page.
        lock.lock()
        defer { lock.unlock() }
        if isPermanentlyEmpty {
            return
        }
        if didAttemptOpen && !isClosed {
            return
        }
        didAttemptOpen = true
        isClosed = false
        for path in databasePaths where reader.loadFile(atPath: path) {
            return
        }
        isPermanentlyEmpty = true
    }
}
