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
///
/// PERF-107-IOS17-P0-FIX-001 (P0-a): the first open no longer runs on the
/// caller's thread. `loadFile(atPath:)` (mmap + parse) is scheduled on a
/// utility-QoS serial queue; `suggestions` never blocks and never sleeps. A
/// lookup that arrives before the load finished returns `[]` (fail-closed, the
/// same shape as a disabled provider) and the one-shot `onLoaded` callback
/// fires after the load so the caller can refresh its visible candidates.
private final class PredictOpenState: Sendable {
    private enum Phase: Sendable {
        case fresh
        case loading
        case ready
        case exhausted
        case closed
    }

    private let lock = OSAllocatedUnfairLock<Phase>(initialState: .fresh)

    /// Claims the load. The winner schedules the background load; losers see
    /// `.loading` and return an empty page instead of waiting.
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

    /// PERF-107-IOS17-P0-FIX-001 (P0-a): a load that finishes after `close()`
    /// must not resurrect the provider — `close` stays the final word until the
    /// next lookup claims a fresh load.
    func markReady() {
        lock.withLock { phase in
            guard phase != .closed else { return }
            phase = .ready
        }
    }

    func markExhausted() {
        lock.withLock { phase in
            guard phase != .closed else { return }
            phase = .exhausted
        }
    }

    func markClosed() {
        lock.withLock { $0 = .closed }
    }

    /// True while the background load is in flight.
    var isLoading: Bool {
        lock.withLock { $0 == .loading }
    }

    /// True once `close()` claimed the provider. A load that finishes after
    /// this point must not publish its snapshot.
    var isClosed: Bool {
        lock.withLock { $0 == .closed }
    }
}

public final class PredictContinuationProvider: ContinuationSuggestionProviding, Sendable {
    /// Longest context suffix the bundled provider considers.
    private static let maximumSuffixLength = 32

    private let databasePaths: [String]
    private let reader = RimePredictDbReader()
    private let openState = PredictOpenState()

    /// Serial queue that owns the one-shot open. Utility QoS keeps the mmap +
    /// parse off the main thread without competing with the user's typing.
    private let loadQueue: DispatchQueue

    /// Thread-safe one-shot completion hook. Called on the load queue once the
    /// database is ready (or definitively unavailable), so the caller can
    /// refresh the visible candidates. `nil` until it is installed.
    private let loadedCallback = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    /// Paths are used in order on the first lookup. Init performs no I/O.
    public init(
        databasePaths: [String],
        loadQueue: DispatchQueue = DispatchQueue(
            label: "rimebridge.predict-continuation-load",
            qos: .utility
        )
    ) {
        self.databasePaths = databasePaths.filter { !$0.isEmpty }
        self.loadQueue = loadQueue
    }

    /// PERF-107-IOS17-P0-FIX-001 (P0-a): installs the refresh hook that fires
    /// after the background load completes. Thread-safe: it may be installed
    /// after the first lookup has already scheduled the load.
    public func setOnLoaded(_ callback: (@Sendable () -> Void)?) {
        loadedCallback.withLock { $0 = callback }
    }

    /// True once the database snapshot is open and usable.
    public var isLoaded: Bool {
        reader.isLoaded
    }

    /// PERF-107-IOS17-P0-FIX-001 (P0-a): schedules the first open without a
    /// lookup. The caller may use this to warm the database during idle time
    /// after the first frame, so the first post-commit lookup finds the
    /// snapshot already open. Never blocks and never performs I/O on the
    /// calling thread; calling it more than once is harmless.
    public func openInBackground() {
        openIfNeeded()
    }

    public func suggestions(for context: String, limit: Int = 8) -> [String] {
        guard limit > 0 else { return [] }
        let text = String(context.suffix(Self.maximumSuffixLength))
        guard !text.isEmpty else { return [] }

        openIfNeeded()
        // Not loaded yet: fail closed with an empty page instead of blocking.
        // The `onLoaded` hook refreshes the candidates once the load lands.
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
    ///
    /// PERF-107-IOS17-P0-FIX-001 (P0-a): the load now runs off-thread, so a
    /// `close()` that lands while the load is still in flight must also drop
    /// the snapshot the load publishes. `close` remains the final word; the
    /// next lookup claims a fresh load.
    public func close() {
        openState.markClosed()
        reader.close()
    }

    /// PERF-107-IOS17-P0-FIX-001 (P0-a): schedules the first open on the
    /// background queue. The caller never waits and never sleeps: the mmap +
    /// parse happens off-main, and a concurrent loser returns an empty page.
    private func openIfNeeded() {
        guard openState.claimLoad() else { return }
        loadQueue.async { [self] in
            var loaded = false
            for path in databasePaths where reader.loadFile(atPath: path) {
                openState.markReady()
                loaded = true
                break
            }
            if !loaded {
                openState.markExhausted()
            }
            // The provider was closed while the load was in flight: drop the
            // snapshot again so `close()` keeps its final-word semantics.
            if openState.isClosed {
                reader.close()
            }
            // The refresh hook runs on the load queue; it must not touch the
            // main actor directly.
            loadedCallback.withLock { $0 }?()
        }
    }
}
