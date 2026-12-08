import Foundation
import os

/// PERF-106-PHASE1-001: thread-safe lazy wrappers around the bundled English
/// and continuation lexicons.
///
/// The `Bundled*Provider.shared` singletons decode a ~249 KB JSON wordlist and
/// validate ~21k entries during initialization. Before this wrapper, that work
/// ran at call-site of `KeyboardController.init` default arguments — i.e. on
/// the main thread before the first frame. These wrappers make that decode
/// lazy: construction is free, `init` schedules one background decode after
/// the first frame (`DeferredLexiconLoader`), and lookups stay pure memory
/// (ADR-0007 discipline: zero file IO on the key-press hot path).
///
/// Sendability comes from `OSAllocatedUnfairLock` state — no `@unchecked`.
public final class DeferredEnglishCandidateProvider: EnglishCandidateProviding, Sendable {
    private struct State: Sendable {
        var underlying: (any EnglishCandidateProviding)?
        var isLoaded = false
        var isLoading = false
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())
    private let loader: @Sendable () -> any EnglishCandidateProviding

    /// True once the underlying wordlist has been decoded and published.
    public var isLoaded: Bool {
        lock.withLock { $0.isLoaded }
    }

    /// Test hook: exposes the currently loaded underlying provider so tests
    /// can verify by identity that a release actually dropped the table and
    /// the next load decodes a fresh instance instead of reusing a static.
    var underlyingProviderForTesting: BundledEnglishCandidateProvider? {
        lock.withLock { $0.underlying as? BundledEnglishCandidateProvider }
    }

    /// Process-wide instance used as the `KeyboardController.init` default.
    /// The bundled decode happens inside `loader`, i.e. only when the deferred
    /// background load actually runs. PERF-106-PHASE2-001 (item 4): the loader
    /// decodes a fresh copy each time so `releaseForMemoryPressure()` truly
    /// frees the table instead of holding a process-wide static alive.
    public static let shared = DeferredEnglishCandidateProvider {
        BundledEnglishCandidateProvider.makeBundledProvider()
    }

    public init(loader: @escaping @Sendable () -> any EnglishCandidateProviding) {
        self.loader = loader
    }

    /// The wordlist version is static metadata, known without decoding. Keeping
    /// it constant means suggestions stay bound to the same version before and
    /// after the deferred load, so a commit can never cross a version swap.
    public var sourceVersion: String {
        BundledEnglishCandidateProvider.contentVersion
    }

    public func candidates(for prefix: String, limit: Int) -> [String] {
        let provider = lock.withLock { $0.underlying }
        // Before the background decode completes the prefix buffer simply has
        // no suggestions yet — the same fail-closed shape as a disabled
        // provider, without ever blocking or touching disk.
        return provider?.candidates(for: prefix, limit: limit) ?? []
    }

    /// Decodes (if needed) and publishes the underlying provider. Called only
    /// from the deferred background queue; never from the key-press path.
    func loadNow() {
        let shouldLoad = lock.withLock { state -> Bool in
            guard !state.isLoaded, !state.isLoading else { return false }
            state.isLoading = true
            return true
        }
        guard shouldLoad else { return }

        // Decode outside the lock so a lookup during load never waits.
        let loaded = loader()

        lock.withLock { state in
            state.underlying = loaded
            state.isLoaded = true
            state.isLoading = false
        }
    }

    /// PERF-106-PHASE1-001: drops the in-memory lookup table so the pages can
    /// be reclaimed under memory pressure. A later `refreshEnglishCandidates`
    /// re-schedules the background load.
    func releaseForMemoryPressure() {
        lock.withLock { state in
            state.underlying = nil
            state.isLoading = false
            state.isLoaded = false
        }
    }
}

/// PERF-106-PHASE1-001: lazy wrapper for the bundled continuation lexicon,
/// mirroring `DeferredEnglishCandidateProvider`.
public final class DeferredContinuationSuggestionProvider: ContinuationSuggestionProviding,
    Sendable
{
    private struct State: Sendable {
        var underlying: (any ContinuationSuggestionProviding)?
        var isLoaded = false
        var isLoading = false
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())
    private let loader: @Sendable () -> any ContinuationSuggestionProviding

    public var isLoaded: Bool {
        lock.withLock { $0.isLoaded }
    }

    public static let shared = DeferredContinuationSuggestionProvider {
        BundledContinuationSuggestionProvider.shared
    }

    public init(loader: @escaping @Sendable () -> any ContinuationSuggestionProviding) {
        self.loader = loader
    }

    public func suggestions(for context: String, limit: Int = 8) -> [String] {
        let provider = lock.withLock { $0.underlying }
        return provider?.suggestions(for: context, limit: limit) ?? []
    }

    func loadNow() {
        let shouldLoad = lock.withLock { state -> Bool in
            guard !state.isLoaded, !state.isLoading else { return false }
            state.isLoading = true
            return true
        }
        guard shouldLoad else { return }

        let loaded = loader()

        lock.withLock { state in
            state.underlying = loaded
            state.isLoaded = true
            state.isLoading = false
        }
    }

    func releaseForMemoryPressure() {
        lock.withLock { state in
            state.underlying = nil
            state.isLoading = false
            state.isLoaded = false
        }
    }
}

/// Schedules the single background lexicon decode after the first frame.
/// Loads run at utility QoS, publish thread-safe via the wrapper locks, and
/// deliver one main-actor completion so the controller can refresh visible
/// candidates when the user is already typing in English mode.
public final class DeferredLexiconLoader: Sendable {
    private static let gateLock = OSAllocatedUnfairLock<Bool>(initialState: true)

    /// Test escape hatch: when false, `schedule` is a no-op so controller
    /// construction is provably decode-free in unit tests.
    public static var isBackgroundLoadingEnabled: Bool {
        get { gateLock.withLock { $0 } }
        set { gateLock.withLock { $0 = newValue } }
    }

    public static let shared = DeferredLexiconLoader()

    private struct State: Sendable {
        var hasScheduledLoad = false
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    public init() {}

    public func schedule(
        english: DeferredEnglishCandidateProvider,
        continuation: DeferredContinuationSuggestionProvider,
        queue: DispatchQueue = DispatchQueue(
            label: "keyboardcore.deferred-lexicon-load",
            qos: .utility
        ),
        onLoaded: @escaping @MainActor @Sendable () -> Void
    ) {
        let shouldLoad = lock.withLock { state -> Bool in
            guard Self.isBackgroundLoadingEnabled, !state.hasScheduledLoad else { return false }
            state.hasScheduledLoad = true
            return true
        }
        guard shouldLoad else { return }

        queue.async {
            english.loadNow()
            continuation.loadNow()
            Task { @MainActor in onLoaded() }
        }
    }

    /// PERF-106-PHASE1-001: after a memory-pressure release the tables must be
    /// loadable again on the next English-mode refresh.
    func markUnloadedAfterMemoryPressure() {
        lock.withLock { $0.hasScheduledLoad = false }
    }

    public func resetForTesting() {
        lock.withLock { $0.hasScheduledLoad = false }
    }
}
