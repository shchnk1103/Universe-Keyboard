import Foundation
import RimeBridgeObjC
import XCTest

@testable import KeyboardCore
@testable import RimeBridge

/// PREDICT-PHASE2-001: the adapter's suffix walk, composition fallback and
/// lifecycle. Uses the same 5,492-byte `predict-fixture.db` as the reader tests.
///
/// PERF-107-IOS17-P0-FIX-001 (P0-a): the first open moved to a background
/// queue, so a lookup that arrives before the load finished returns an empty
/// page instead of blocking. The tests below wait for the load and then assert
/// the unchanged suffix-walk semantics.
final class PredictContinuationAdapterTests: XCTestCase {

    private enum Fixture {
        static var directory: URL {
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("Fixtures")
        }
        static var database: String { directory.appendingPathComponent("predict-fixture.db").path }
        static var missing: String { directory.appendingPathComponent("absent.db").path }
    }

    private struct StaticProvider: ContinuationSuggestionProviding {
        let values: [String]
        func suggestions(for context: String, limit: Int = 8) -> [String] {
            Array(values.prefix(max(0, limit)))
        }
    }

    /// PERF-107-IOS17-P0-FIX-001 (P0-a): waits for the background load to land.
    /// The provider owns the queue, so the test only observes `isLoaded`.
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

    func testLongestSuffixWins() {
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database])
        _ = waitForLoad(provider)
        // "我键盘": 3-char suffix misses, 2-char "键盘" hits.
        XCTAssertEqual(provider.suggestions(for: "我键盘", limit: 8), ["布局"])
        // "我苹果电": 4 and 3 miss, 3-char "苹果电" hits.
        XCTAssertEqual(provider.suggestions(for: "我苹果电", limit: 8), ["脑"])
    }

    func testExactKeyMissFallsThroughToJSONProvider() {
        let predict = PredictContinuationProvider(databasePaths: [Fixture.database])
        _ = waitForLoad(predict)
        let composite = CompositeContinuationSuggestionProvider([
            predict, StaticProvider(values: ["甲", "乙"]),
        ])
        // "XYZ" has no predict entry at any suffix length.
        XCTAssertEqual(composite.suggestions(for: "XYZ", limit: 8), ["甲", "乙"])
    }

    func testCompositeDeduplicatesAndCapsAtEight() {
        let predict = PredictContinuationProvider(databasePaths: [Fixture.database])
        _ = waitForLoad(predict)
        let json = StaticProvider(values: ["布局", "一", "二", "三", "四", "五", "六", "七", "八"])
        let composite = CompositeContinuationSuggestionProvider([predict, json])
        let merged = composite.suggestions(for: "键盘", limit: 8)
        XCTAssertEqual(merged.first, "布局")
        XCTAssertEqual(Set(merged).count, merged.count, "no duplicate across providers")
        XCTAssertLessThanOrEqual(merged.count, 8)
    }

    func testInitDoesNoIOAndMissingFileIsEmptyNotAnError() {
        // Init only stores strings; the first lookup returns empty for a
        // missing database instead of raising or crashing.
        let provider = PredictContinuationProvider(databasePaths: [Fixture.missing])
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), [])
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), [])
    }

    func testCloseThenLookupReopensLazily() {
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database])
        _ = waitForLoad(provider)
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), ["布局"])
        provider.close()
        // PERF-107-IOS17-P0-FIX-001 (P0-a): the reopen is scheduled on the
        // background queue too, so the first lookup after the close is empty
        // and the next one (after the load) answers again.
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), [])
        _ = waitForLoad(provider)
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), ["布局"])
    }

    func testFirstReadablePathWins() {
        let provider = PredictContinuationProvider(databasePaths: [
            Fixture.missing, Fixture.database,
        ])
        _ = waitForLoad(provider)
        XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), ["布局"])
    }

    func testGeneratedDatabaseFirstQueryLatencyAndResidentDelta() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let database = root.appendingPathComponent("Universe Keyboard/RimeBuiltin/predict.db")
        guard FileManager.default.fileExists(atPath: database.path) else {
            throw XCTSkip("generated predict.db is not present in this checkout")
        }

        let reader = RimePredictDbReader()
        let before = try Self.residentSize()
        let started = CFAbsoluteTimeGetCurrent()
        XCTAssertTrue(reader.loadFile(atPath: database.path))
        _ = reader.lookupCandidates(forKey: "今天", limit: 8)
        let firstQueryMilliseconds = (CFAbsoluteTimeGetCurrent() - started) * 1_000
        let after = try Self.residentSize()
        let fileBytes = (try? FileManager.default.attributesOfItem(atPath: database.path)[.size] as? Int) ?? nil
        let latency = String(format: "%.3f", firstQueryMilliseconds)
        print(
            "PREDICT_DB_FIRST_QUERY_MS=\(latency) "
                + "PREDICT_DB_RESIDENT_DELTA_BYTES=\(after - before) "
                + "PREDICT_DB_FILE_BYTES=\(fileBytes ?? 0)"
        )
        reader.close()
    }

    private static func residentSize() throws -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            throw NSError(domain: "mach_task_basic_info", code: Int(result))
        }
        return Int(info.resident_size)
    }

    func testHundredConcurrentLookupsNeverTear() {
        let provider = PredictContinuationProvider(databasePaths: [Fixture.database])
        _ = waitForLoad(provider)
        let expected = ["布局"]
        DispatchQueue.concurrentPerform(iterations: 100) { _ in
            XCTAssertEqual(provider.suggestions(for: "键盘", limit: 8), expected)
        }
        provider.close()
    }
}
