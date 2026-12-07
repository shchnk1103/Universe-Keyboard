import XCTest
import os

@testable import KeyboardCore

/// PERF-106-PHASE1-001: the bundled English/continuation lexicon decode must
/// not run at `KeyboardController` construction (default arguments), and the
/// deferred wrappers must publish thread-safe lookups once loaded.
@MainActor
final class DeferredLexiconProviderTests: XCTestCase {
    override func setUp() async throws {
        DeferredLexiconLoader.isBackgroundLoadingEnabled = false
        DeferredLexiconLoader.shared.resetForTesting()
        DeferredEnglishCandidateProvider.shared.releaseForMemoryPressure()
        DeferredContinuationSuggestionProvider.shared.releaseForMemoryPressure()
    }

    override func tearDown() async throws {
        DeferredLexiconLoader.isBackgroundLoadingEnabled = true
        DeferredLexiconLoader.shared.resetForTesting()
        DeferredEnglishCandidateProvider.shared.releaseForMemoryPressure()
        DeferredContinuationSuggestionProvider.shared.releaseForMemoryPressure()
    }

    func testControllerConstructionDoesNotDecodeBundledWordlist() {
        let controller = KeyboardController()

        XCTAssertTrue(
            controller.englishCandidateProvider is DeferredEnglishCandidateProvider,
            "Default english provider must be the lazy wrapper, not a decoded wordlist."
        )
        XCTAssertTrue(
            controller.continuationSuggestionProvider is DeferredContinuationSuggestionProvider,
            "Default continuation provider must be the lazy wrapper."
        )
        XCTAssertFalse(
            (controller.englishCandidateProvider as? DeferredEnglishCandidateProvider)?.isLoaded
                ?? true,
            "No decode may happen before the first frame."
        )
        XCTAssertFalse(
            (controller.continuationSuggestionProvider as? DeferredContinuationSuggestionProvider)?
                .isLoaded ?? true
        )
    }

    func testDeferredEnglishProviderStaysEmptyUntilLoadedThenServesPrefixLookups() {
        let counter = OSAllocatedUnfairLock<Int>(initialState: 0)
        let provider = DeferredEnglishCandidateProvider {
            counter.withLock { $0 += 1 }
            return BundledEnglishCandidateProvider(
                words: ["apple", "apply", "banana"],
                sourceVersion: BundledEnglishCandidateProvider.contentVersion
            )
        }

        // Before the background load: no decode, no suggestions, stable version.
        XCTAssertEqual(counter.withLock { $0 }, 0)
        XCTAssertEqual(provider.sourceVersion, BundledEnglishCandidateProvider.contentVersion)
        XCTAssertTrue(provider.candidates(for: "ap").isEmpty)

        provider.loadNow()

        XCTAssertEqual(counter.withLock { $0 }, 1)
        XCTAssertTrue(provider.isLoaded)
        XCTAssertEqual(provider.candidates(for: "ap"), ["apple", "apply"])
        XCTAssertEqual(provider.candidates(for: "b"), ["banana"])
        XCTAssertTrue(provider.candidates(for: "z").isEmpty)
    }

    func testDeferredContinuationProviderStaysEmptyUntilLoaded() {
        let provider = DeferredContinuationSuggestionProvider {
            BundledContinuationSuggestionProvider(entries: [
                ContinuationEntry(context: "今天", suggestions: ["天气"])
            ])
        }

        XCTAssertTrue(provider.suggestions(for: "今天").isEmpty)

        provider.loadNow()

        XCTAssertEqual(provider.suggestions(for: "今天"), ["天气"])
    }

    func testDeferredLexiconLoaderRunsLoadOnceOnBackgroundQueueAndReportsCompletion()
        async throws
    {
        DeferredLexiconLoader.isBackgroundLoadingEnabled = true
        let english = DeferredEnglishCandidateProvider {
            BundledEnglishCandidateProvider(words: ["word"], sourceVersion: "test")
        }
        let continuation = DeferredContinuationSuggestionProvider {
            BundledContinuationSuggestionProvider(entries: [])
        }
        let loaded = expectation(description: "onLoaded")
        let loader = DeferredLexiconLoader()
        let queue = DispatchQueue(label: "test.lexicon-load")

        loader.schedule(
            english: english,
            continuation: continuation,
            queue: queue
        ) {
            XCTAssertTrue(english.isLoaded)
            XCTAssertTrue(continuation.isLoaded)
            loaded.fulfill()
        }
        await fulfillment(of: [loaded], timeout: 5)

        // A second schedule must be a no-op (single decode per load cycle).
        let again = expectation(description: "second-schedule-completion")
        again.isInverted = true
        loader.schedule(english: english, continuation: continuation, queue: queue) {
            again.fulfill()
        }
        await fulfillment(of: [again], timeout: 0.2)
    }

    func testControllerRefreshesEnglishCandidatesAfterDeferredLoad() async throws {
        // Typing re-schedules the deferred load, so keep background loading
        // disabled for the "before the load" phase to make it deterministic.
        DeferredLexiconLoader.isBackgroundLoadingEnabled = false
        DeferredLexiconLoader.shared.resetForTesting()
        let english = DeferredEnglishCandidateProvider {
            BundledEnglishCandidateProvider(
                words: ["apple", "apply"],
                sourceVersion: BundledEnglishCandidateProvider.contentVersion
            )
        }
        let continuation = DeferredContinuationSuggestionProvider {
            BundledContinuationSuggestionProvider(entries: [])
        }
        let controller = KeyboardController(
            state: KeyboardState(inputMode: .english),
            englishCandidateProvider: english
        )
        var loadCallbackFired = false
        controller.onDeferredLexiconsLoaded = { loadCallbackFired = true }

        // Type before the load finishes: fail-closed empty suggestions.
        _ = controller.noteEnglishKeyInput("a")
        _ = controller.noteEnglishKeyInput("p")
        XCTAssertEqual(controller.state.englishCandidate.prefix, "ap")
        XCTAssertTrue(controller.state.englishCandidate.suggestions.isEmpty)

        english.loadNow()
        continuation.loadNow()
        // Re-schedule mirrors what the loader would do after the background
        // decode; the main-actor completion refreshes the visible candidates.
        DeferredLexiconLoader.isBackgroundLoadingEnabled = true
        DeferredLexiconLoader.shared.resetForTesting()
        controller.scheduleDeferredLexiconLoadIfNeeded()

        for _ in 0..<100 where !loadCallbackFired {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(loadCallbackFired, "onDeferredLexiconsLoaded must fire after the load.")
        XCTAssertEqual(controller.state.englishCandidate.suggestions, ["apple", "apply"])
    }

    func testMemoryPressureReleaseDropsNonEnglishLookupTablesAndKeepsRimeEngine() {
        let english = DeferredEnglishCandidateProvider {
            BundledEnglishCandidateProvider(words: ["apple"], sourceVersion: "test")
        }
        let continuation = DeferredContinuationSuggestionProvider {
            BundledContinuationSuggestionProvider(entries: [])
        }
        let controller = KeyboardController(
            state: KeyboardState(inputMode: .chinese),
            continuationSuggestionProvider: continuation,
            englishCandidateProvider: english
        )
        english.loadNow()
        continuation.loadNow()
        controller.enableDefaultRimeEngine()
        let engineBefore = controller.underlyingRimeEngine

        let released = controller.releaseNonEssentialLexiconMemory()

        XCTAssertTrue(released)
        XCTAssertFalse(english.isLoaded)
        XCTAssertFalse(continuation.isLoaded)
        XCTAssertTrue(english.candidates(for: "ap").isEmpty)
        // Rime must never be shut down or restarted by the memory-warning path.
        XCTAssertTrue(engineBefore != nil)
        XCTAssertTrue(controller.underlyingRimeEngine != nil)
        XCTAssertTrue(controller.state.englishCandidate.suggestions.isEmpty)
    }

    func testMemoryPressureReleaseKeepsTablesWhileEnglishModeIsActive() {
        let english = DeferredEnglishCandidateProvider {
            BundledEnglishCandidateProvider(words: ["apple"], sourceVersion: "test")
        }
        let controller = KeyboardController(
            state: KeyboardState(inputMode: .english),
            englishCandidateProvider: english
        )
        english.loadNow()

        let released = controller.releaseNonEssentialLexiconMemory()

        XCTAssertFalse(released)
        XCTAssertTrue(english.isLoaded)
        XCTAssertEqual(english.candidates(for: "ap"), ["apple"])
    }

    func testReleasedTablesReloadOnNextEnglishRefresh() async throws {
        DeferredLexiconLoader.isBackgroundLoadingEnabled = true
        DeferredLexiconLoader.shared.resetForTesting()
        let english = DeferredEnglishCandidateProvider {
            BundledEnglishCandidateProvider(words: ["apple"], sourceVersion: "test")
        }
        let controller = KeyboardController(
            state: KeyboardState(inputMode: .chinese),
            englishCandidateProvider: english
        )
        english.loadNow()
        XCTAssertTrue(controller.releaseNonEssentialLexiconMemory())
        XCTAssertFalse(english.isLoaded)
        XCTAssertTrue(english.candidates(for: "ap").isEmpty)

        // Switching to English and typing must itself re-schedule the deferred
        // decode — nothing else calls `loadNow` in production. Suggestions stay
        // fail-closed empty until the background load republishes the table.
        controller.state.inputMode = .english
        var reloaded = false
        controller.onDeferredLexiconsLoaded = { reloaded = true }
        _ = controller.noteEnglishKeyInput("a")
        _ = controller.noteEnglishKeyInput("p")
        XCTAssertEqual(controller.state.englishCandidate.prefix, "ap")

        for _ in 0..<100 where !reloaded {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(reloaded, "typing after a memory-pressure release must re-schedule the load")
        XCTAssertTrue(english.isLoaded)
        XCTAssertEqual(english.candidates(for: "ap"), ["apple"])
        XCTAssertEqual(controller.state.englishCandidate.suggestions, ["apple"])
    }
}
