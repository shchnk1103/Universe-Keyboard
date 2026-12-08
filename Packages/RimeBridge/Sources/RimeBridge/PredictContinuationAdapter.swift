import Foundation
import KeyboardCore
import RimeBridgeObjC
import os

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
/// The mutable open/close bookkeeping lives in a lock-confined box so the
/// provider itself stays a plain `Sendable` class. `OSAllocatedUnfairLock` is
/// `Sendable` when its state is, so no unchecked conformance is needed.
private final class PredictOpenState: Sendable {
    private enum Phase: Sendable {
        case fresh
        case loading
        case ready
        case exhausted
        case closed
    }

    private let lock = OSAllocatedUnfairLock<Phase>(initialState: .fresh)

    /// Claims the load. The winner performs `loadFile`; losers observe
    /// `.loading` and wait for the winner instead of returning empty pages.
    func claimLoad() -> Bool {
        lock.withLock { phase in
            switch phase {
            case .fresh, .closed:
                phase = .loading
                return true
            case .loading, .ready, .exhausted:
                return false
            }
        }
    }

    func markReady() {
        lock.withLock { $0 = .ready }
    }

    func markExhausted() {
        lock.withLock { $0 = .exhausted }
    }

    func markClosed() {
        lock.withLock { $0 = .closed }
    }

    /// True while another caller is performing the initial load.
    var isLoading: Bool {
        lock.withLock { $0 == .loading }
    }
}

public final class PredictContinuationProvider: ContinuationSuggestionProviding, Sendable {
    /// Longest context suffix the bundled provider considers.
    private static let maximumSuffixLength = 32

    private let databasePaths: [String]
    private let reader = RimePredictDbReader()
    private let openState = PredictOpenState()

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
        openState.markClosed()
        reader.close()
    }

    /// Lazily opens the first readable database. Both paths missing leaves the
    /// provider permanently empty rather than raising an error.
    private func openIfNeeded() {
        // The load decision is serialized: the first lookup opens while holding
        // PredictOpenState's lock, so concurrent lookups block on the lock
        // (not on a nil snapshot) and never observe a spurious empty page.
        // Reader-internal safety is unchanged.
        if openState.claimLoad() {
            var loaded = false
            for path in databasePaths where reader.loadFile(atPath: path) {
                openState.markReady()
                loaded = true
                break
            }
            if !loaded {
                openState.markExhausted()
            }
            return
        }
        // A concurrent first lookup is loading right now: wait briefly for the
        // winner instead of returning a spurious empty page.
        var waited = 0
        while openState.isLoading, waited < 100 {
            usleep(10_000)
            waited += 1
        }
    }
}
