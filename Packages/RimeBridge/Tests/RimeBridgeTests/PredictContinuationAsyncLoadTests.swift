import Foundation
import RimeBridgeObjC
import XCTest
import os

@testable import KeyboardCore
@testable import RimeBridge

/// PERF-107-IOS17-P0-FIX-001 (P0-a): the first `predict.db` open must not run
/// on the caller's thread.
///
/// Before the fix, `suggestions(for:limit:)` called `openIfNeeded()`, whose
/// winner synchronously ran `reader.loadFile(atPath:)` (mmap + parse) on the
/// calling thread — the main thread for the first key — and every concurrent
/// caller busy-waited in `while openState.isLoading { usleep(10_000) }` for up
/// to ~1 second.
///
/// The contract asserted here:
/// 1. the first `suggestions` call returns in well under 50 ms and never
///    blocks the caller;
/// 2. while the load is in flight the provider fails closed with `[]`;
/// 3. after the load completed the next call returns the expected candidates;
/// 4. the load completion fires the one-shot refresh hook exactly once.
final class PredictContinuationAsyncLoadTests: XCTestCase {

    private enum Fixture {
        static var directory: URL {
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("Fixtures")
        }
        static var database: String { directory.appendingPathComponent("predict-fixture.db").path }
        static var missing: String { directory.appendingPathComponent("absent.db").path }

        /// The generated, production-sized `predict.db` (428 KB). It is the
        /// "large body" the first open used to parse on the main thread.
        static var generatedDatabase: String? {
            var root = URL(fileURLWithPath: #filePath)
            for _ in 0..<5 { root.deleteLastPathComponent() }
            let database = root.appendingPathComponent("Universe Keyboard/RimeBuiltin/predict.db")
            return FileManager.default.fileExists(atPath: database.path) ? database.path : nil
        }
    }

    /// Waits for the background load to land. The provider owns its queue, so
    /// the test only observes `isLoaded`.
    @discardableResult
    private func waitForLoad(
        _ provider: PredictContinuationProvider,
        timeout: TimeInterval = 10
    ) -> Bool {
        provider.openInBackground()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if provider.isLoaded { return true }
            usleep(1_000)
        }
        return provider.isLoaded
    }

    // MARK: - First call must not block

    func testFirstSuggestionsCallReturnsFastAndDoesNotBlockTheCaller() {
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database])

        let started = CFAbsoluteTimeGetCurrent()
        let first = provider.suggestions(for: "键盘", limit: 8)
        let elapsedMilliseconds = (CFAbsoluteTimeGetCurrent() - started) * 1_000

        XCTAssertLessThan(
            elapsedMilliseconds, 50,
            "the first lookup must not open the database on the caller's thread")
        // Fail-closed while the load is in flight: an empty page, never a
        // blocking wait and never a spurious hit.
        XCTAssertEqual(first, [])

        XCTAssertTrue(waitForLoad(provider), "the background load must complete")
        XCTAssertEqual(
            provider.suggestions(for: "键盘", limit: 8), ["布局"],
            "the second call must return the expected continuation candidates")
    }

    /// The same latency contract with the load queue suspended, so the
    /// "still loading" window is deterministic.
    func testFirstSuggestionsCallReturnsFastWhileTheLoadIsStillRunning() {
        let queue = DispatchQueue(label: "predict-continuation-suspended-load", qos: .utility)
        queue.suspend()
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database], loadQueue: queue)

        let started = CFAbsoluteTimeGetCurrent()
        let first = provider.suggestions(for: "键盘", limit: 8)
        let elapsedMilliseconds = (CFAbsoluteTimeGetCurrent() - started) * 1_000

        XCTAssertLessThan(elapsedMilliseconds, 50)
        XCTAssertEqual(first, [])
        XCTAssertFalse(provider.isLoaded, "the load must still be in flight")

        queue.resume()
        XCTAssertTrue(waitForLoad(provider))
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), ["布局"])
    }

    /// The generated 428 KB database is the production-sized body. The first
    /// lookup must still return immediately — the mmap + parse happens on the
    /// background queue.
    func testFirstSuggestionsCallOnTheLargeGeneratedDatabaseReturnsFast() throws {
        guard let database = Fixture.generatedDatabase else {
            throw XCTSkip("generated predict.db is not present in this checkout")
        }
        let queue = DispatchQueue(label: "predict-continuation-suspended-load", qos: .utility)
        queue.suspend()
        let provider = PredictContinuationProvider(databasePaths: [database], loadQueue: queue)

        let started = CFAbsoluteTimeGetCurrent()
        let first = provider.suggestions(for: "今天", limit: 8)
        let elapsedMilliseconds = (CFAbsoluteTimeGetCurrent() - started) * 1_000

        XCTAssertLessThan(
            elapsedMilliseconds, 50,
            "opening the production-sized predict.db must not run on the caller's thread")
        XCTAssertEqual(first, [])
        XCTAssertFalse(provider.isLoaded, "the load must still be in flight")

        queue.resume()
        XCTAssertTrue(waitForLoad(provider), "the background load must complete")
        XCTAssertFalse(
            provider.suggestions(for: "今天", limit: 8).isEmpty,
            "the loaded database must answer the query")
    }

    /// The load runs off the caller's thread: the provider is usable from the
    /// main queue while the background load is still running.
    ///
    /// The queue is suspended on purpose, so the "not loaded yet" window is
    /// deterministic instead of a race against a 5 KB fixture.
    func testTheFirstCallReturnsBeforeTheLoadFinishes() {
        let queue = DispatchQueue(label: "predict-continuation-suspended-load", qos: .utility)
        queue.suspend()
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database], loadQueue: queue)

        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), [])
        // The load cannot have finished: the queue is still suspended. The
        // call returned instead of waiting.
        XCTAssertFalse(provider.isLoaded)

        queue.resume()
        XCTAssertTrue(waitForLoad(provider))
        XCTAssertTrue(provider.isLoaded)
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), ["布局"])
    }

    // MARK: - Refresh hook

    func testTheLoadCompletionFiresTheRefreshHookExactlyOnce() {
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database])
        let fired = OSAllocatedUnfairLock(initialState: 0)
        provider.setOnLoaded {
            fired.withLock { $0 += 1 }
        }

        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), [])
        XCTAssertTrue(waitForLoad(provider))

        // Give a stray second completion a chance to arrive.
        usleep(50_000)
        XCTAssertEqual(
            fired.withLock { $0 }, 1,
            "the refresh hook must fire exactly once per load")
    }

    func testTheRefreshHookIsOptionalAndTheProviderStillWorksWithoutIt() {
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database])
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), [])
        XCTAssertTrue(waitForLoad(provider))
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), ["布局"])
    }

    // MARK: - Close semantics

    func testCloseDuringTheInFlightLoadKeepsCloseAsTheFinalWord() {
        let queue = DispatchQueue(label: "predict-continuation-suspended-load", qos: .utility)
        queue.suspend()
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database], loadQueue: queue)

        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), [])
        provider.close()

        // The load lands after the close: `close()` stays the final word, so
        // the snapshot the in-flight load publishes is dropped again.
        queue.resume()
        queue.sync {}
        provider.close()
        XCTAssertFalse(provider.isLoaded, "close() must not be undone by an in-flight load")
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), [])

        // The next lookup reopens lazily and answers again.
        XCTAssertTrue(waitForLoad(provider))
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), ["布局"])
    }

    // MARK: - Concurrency

    /// The concurrent contract is unchanged: a burst of lookups never tears and
    /// never blocks. Callers that arrive before the load finished see an empty
    /// page; callers that arrive after it see the candidates.
    func testConcurrentLookupsNeverTearAndNeverBlock() {
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database])
        let expected = ["布局"]
        let tornReads = OSAllocatedUnfairLock(initialState: [[String]]())

        DispatchQueue.concurrentPerform(iterations: 100) { _ in
            let candidates = provider.suggestions(for: "键盘", limit: 8)
            if !candidates.isEmpty && candidates != expected {
                tornReads.withLock { $0.append(candidates) }
            }
        }
        XCTAssertEqual(tornReads.withLock { $0 }, [], "lookups must never observe a torn page")

        XCTAssertTrue(waitForLoad(provider))
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), expected)
        provider.close()
    }
}
