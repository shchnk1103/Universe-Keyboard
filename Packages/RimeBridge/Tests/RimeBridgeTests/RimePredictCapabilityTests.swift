import Foundation
import RimeBridge
@preconcurrency import RimeBridgeObjC
import XCTest

/// PREDICT Phase 1b contract for the read-only `predict.db` reader.
///
/// The fixture proves the private-header ABI clone against the real
/// `librime-predict` static library: `Load()` succeeding is not enough, the
/// two-character lookup must return the candidates the builder wrote, in
/// database order. Every negative control asserts `NO` plus `@[]` instead of a
/// crash, and the reload/close cases assert the previous snapshot survives.
final class RimePredictCapabilityTests: XCTestCase {
    // MARK: - Fixtures

    private enum Fixture {
        static let happy = "predict-fixture"
        static let corrupt = "corrupt"
        static let wrongFormat = "wrong-format"
        static let missing = "definitely-missing-predict-fixture"

        /// `Tests/RimeBridgeTests/Fixtures`, reached by `#filePath` the same
        /// way every other fixture in this suite is reached (works for both
        /// `swift test` and the Xcode scheme without bundle accessors).
        static func directory() throws -> URL {
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("Fixtures", isDirectory: true)
        }

        static func path(_ name: String, extension ext: String = "db") throws -> String {
            try directory().appendingPathComponent("\(name).\(ext)").path
        }
    }

    /// Two-character key with two candidates, weights 4000 and 3800.
    private let twoCharacterKey = "苹果"
    /// Single-character key with three candidates, weights 5000/4000/3800.
    private let threeCandidateKey = "苹"
    /// Three-character key, used where a rejection must not depend on the
    /// candidate count of the probed key.
    private let threeCharacterProbe = "键盘布"

    // MARK: - Capability flag

    func testPredictModuleIsCompiledIn() {
        XCTAssertTrue(
            RimeDeployer.predictModuleCompiledIn(),
            "the predict static plugin must be linked into RimeBridgeObjC")
        XCTAssertTrue(
            RimeBridgeCapabilities.predictModuleCompiledIn,
            "RimeBridgeCapabilities must mirror the ObjC capability flag")
    }

    func testPredictIsNotPartOfTheDeploymentModules() {
        let modules = RimeBridgeCapabilities.deploymentModules
        XCTAssertFalse(
            modules.contains("predict"),
            "predict must stay out of the session module list; the reader is static: \(modules)")
        XCTAssertEqual(
            RimeDeployer.configuredModules().map { String(describing: $0) },
            modules,
            "deploymentModules must stay the single source of the session module list")
    }

    // MARK: - Real lookup

    func testLoadsFixtureAndReturnsTwoCharacterKeyCandidatesInDatabaseOrder() throws {
        let reader = RimePredictDbReader()
        XCTAssertTrue(reader.loadFile(atPath: try Fixture.path(Fixture.happy)))
        XCTAssertTrue(reader.isLoaded)
        XCTAssertEqual(
            reader.loadedFilePath.map { URL(fileURLWithPath: $0).lastPathComponent },
            "\(Fixture.happy).db")

        let candidates = reader.lookupCandidates(forKey: twoCharacterKey, limit: 8)
        XCTAssertFalse(candidates.isEmpty, "a real fixture lookup must never be empty")
        XCTAssertEqual(
            candidates, ["手机", "电脑"],
            "candidates must come back in database (weight-descending) order")
        reader.close()
    }

    func testEveryFixtureKeyRoundTripsThroughTheReader() throws {
        let reader = RimePredictDbReader()
        XCTAssertTrue(reader.loadFile(atPath: try Fixture.path(Fixture.happy)))

        let expected: [(String, [String])] = [
            ("中", ["文", "文输入"]),
            ("中文", ["输入"]),
            ("中文输", ["入"]),
            ("屏", ["幕", "幕键盘"]),
            ("屏幕", ["键盘"]),
            ("屏幕键", ["盘"]),
            ("手", ["机"]),
            ("苹", ["果", "果手机", "果电脑"]),
            ("苹果", ["手机", "电脑"]),
            ("苹果手", ["机"]),
            ("苹果电", ["脑"]),
            ("输", ["入法", "入"]),
            ("输入", ["法"]),
            ("键", ["盘", "盘布局"]),
            ("键盘", ["布局"]),
            ("键盘布", ["局"]),
        ]
        for (key, candidates) in expected {
            XCTAssertEqual(reader.lookupCandidates(forKey: key, limit: 8), candidates, key)
        }
        reader.close()
    }

    // MARK: - Limit and duplicate semantics

    func testLimitTruncatesWithoutReorderingOrDeduplicating() throws {
        let reader = RimePredictDbReader()
        XCTAssertTrue(reader.loadFile(atPath: try Fixture.path(Fixture.happy)))

        let all = reader.lookupCandidates(forKey: threeCandidateKey, limit: 8)
        XCTAssertEqual(all, ["果", "果手机", "果电脑"])
        XCTAssertEqual(
            Set(all).count, all.count,
            "a v1 predict database holds each text once; the reader must not add duplicates")

        XCTAssertEqual(reader.lookupCandidates(forKey: threeCandidateKey, limit: 1), ["果"])
        XCTAssertEqual(
            reader.lookupCandidates(forKey: threeCandidateKey, limit: 2), ["果", "果手机"])
        XCTAssertEqual(
            reader.lookupCandidates(forKey: threeCandidateKey, limit: 3), all)
        XCTAssertEqual(
            reader.lookupCandidates(forKey: threeCandidateKey, limit: 1024), all,
            "a limit above the stored count returns every candidate once")
        // Repeated reads are pure: same input, same output, same order.
        XCTAssertEqual(reader.lookupCandidates(forKey: threeCandidateKey, limit: 8), all)
        reader.close()
    }

    // MARK: - Empty and degenerate inputs

    func testLookupWithoutLoadReturnsEmptyArray() {
        let reader = RimePredictDbReader()
        XCTAssertFalse(reader.isLoaded)
        XCTAssertNil(reader.loadedFilePath)
        XCTAssertEqual(reader.lookupCandidates(forKey: twoCharacterKey, limit: 8), [])
        reader.close()
    }

    func testEmptyKeyAndNonPositiveLimitReturnEmptyArray() throws {
        let reader = RimePredictDbReader()
        XCTAssertTrue(reader.loadFile(atPath: try Fixture.path(Fixture.happy)))

        XCTAssertEqual(reader.lookupCandidates(forKey: "", limit: 8), [])
        XCTAssertEqual(reader.lookupCandidates(forKey: threeCandidateKey, limit: 0), [])
        XCTAssertEqual(reader.lookupCandidates(forKey: threeCandidateKey, limit: -1), [])
        XCTAssertEqual(
            reader.lookupCandidates(forKey: threeCandidateKey, limit: Int.min), [],
            "the limit conversion must not overflow")
        reader.close()
    }

    func testUnknownKeyReturnsEmptyArrayWithoutCrashing() throws {
        let reader = RimePredictDbReader()
        XCTAssertTrue(reader.loadFile(atPath: try Fixture.path(Fixture.happy)))
        XCTAssertEqual(reader.lookupCandidates(forKey: "苹X", limit: 8), [])
        XCTAssertEqual(reader.lookupCandidates(forKey: "苹果手机电脑", limit: 8), [])
        XCTAssertTrue(reader.isLoaded, "a miss must not disturb the loaded snapshot")
        reader.close()
    }

    // MARK: - Rejection paths

    func testEmptyPathReturnsNo() {
        let reader = RimePredictDbReader()
        XCTAssertFalse(reader.loadFile(atPath: ""))
        XCTAssertFalse(reader.isLoaded)
    }

    func testMissingFileReturnsNoAndEmptyArray() {
        let reader = RimePredictDbReader()
        let missing = (try? Fixture.path(Fixture.missing)) ?? "/nonexistent/predict.db"
        XCTAssertFalse(reader.loadFile(atPath: missing))
        XCTAssertFalse(reader.isLoaded)
        XCTAssertEqual(reader.lookupCandidates(forKey: threeCandidateKey, limit: 8), [])
    }

    func testDirectoryPathReturnsNo() throws {
        let reader = RimePredictDbReader()
        XCTAssertFalse(reader.loadFile(atPath: try Fixture.directory().path))
        XCTAssertFalse(reader.isLoaded)
    }

    func testCorruptFileReturnsNoAndEmptyArray() throws {
        let reader = RimePredictDbReader()
        XCTAssertFalse(reader.loadFile(atPath: try Fixture.path(Fixture.corrupt)))
        XCTAssertFalse(reader.isLoaded)
        XCTAssertEqual(reader.lookupCandidates(forKey: threeCharacterProbe, limit: 8), [])
    }

    func testWrongFormatFileReturnsNoAndEmptyArray() throws {
        let reader = RimePredictDbReader()
        XCTAssertFalse(reader.loadFile(atPath: try Fixture.path(Fixture.wrongFormat)))
        XCTAssertFalse(reader.isLoaded)
        XCTAssertEqual(reader.lookupCandidates(forKey: threeCharacterProbe, limit: 8), [])
    }

    func testFailedLoadKeepsThePreviousSnapshot() throws {
        let reader = RimePredictDbReader()
        let good = try Fixture.path(Fixture.happy)
        XCTAssertTrue(reader.loadFile(atPath: good))
        let before = reader.lookupCandidates(forKey: twoCharacterKey, limit: 8)
        XCTAssertEqual(before, ["手机", "电脑"])

        for rejected in [
            Fixture.corrupt, Fixture.wrongFormat, Fixture.missing,
        ] {
            XCTAssertFalse(
                reader.loadFile(atPath: try Fixture.path(rejected)),
                "\(rejected) must be rejected")
            XCTAssertTrue(reader.isLoaded, "a failed load must not close the previous database")
            XCTAssertEqual(
                reader.loadedFilePath.map { URL(fileURLWithPath: $0).lastPathComponent },
                "\(Fixture.happy).db")
            XCTAssertEqual(
                reader.lookupCandidates(forKey: twoCharacterKey, limit: 8), before,
                "a failed load must keep the previous snapshot usable")
        }
        reader.close()
    }

    func testCloseIsIdempotentAndReleasesTheSnapshot() throws {
        let reader = RimePredictDbReader()
        XCTAssertTrue(reader.loadFile(atPath: try Fixture.path(Fixture.happy)))
        reader.close()
        XCTAssertFalse(reader.isLoaded)
        XCTAssertNil(reader.loadedFilePath)
        XCTAssertEqual(reader.lookupCandidates(forKey: twoCharacterKey, limit: 8), [])

        reader.close()
        reader.close()
        XCTAssertFalse(reader.isLoaded)

        // A closed reader can load again.
        XCTAssertTrue(reader.loadFile(atPath: try Fixture.path(Fixture.happy)))
        XCTAssertEqual(reader.lookupCandidates(forKey: twoCharacterKey, limit: 8), ["手机", "电脑"])
        reader.close()
    }

    func testReloadReplacesTheSnapshot() throws {
        let reader = RimePredictDbReader()
        XCTAssertTrue(reader.loadFile(atPath: try Fixture.path(Fixture.happy)))
        XCTAssertTrue(reader.loadFile(atPath: try Fixture.path(Fixture.happy)))
        XCTAssertEqual(reader.lookupCandidates(forKey: twoCharacterKey, limit: 8), ["手机", "电脑"])
        reader.close()
    }

    // MARK: - Concurrency

    /// `RimePredictDbReader` is `@unchecked Sendable`: the only mutable state is
    /// the lock-protected snapshot, and every lookup is a pure read of an
    /// immutable `mmap`. This test is the promise that makes the annotation
    /// legitimate — lookups run while another thread reloads and closes.
    func testConcurrentLookupsDuringReloadAndCloseAreSafe() throws {
        let reader = RimePredictDbReader()
        let good = try Fixture.path(Fixture.happy)
        XCTAssertTrue(reader.loadFile(atPath: good))

        let rejected = try Fixture.path(Fixture.wrongFormat)
        let iterations = 400
        let expected = ["手机", "电脑"]
        let observed = TearingRecorder()

        DispatchQueue.concurrentPerform(iterations: iterations) { index in
            if index % 40 == 0 {
                _ = reader.loadFile(atPath: rejected)
                _ = reader.loadFile(atPath: good)
            } else if index % 97 == 0 {
                reader.close()
            } else {
                let candidates = reader.lookupCandidates(forKey: "苹果", limit: 8)
                // Only two states are legal: the full snapshot, or the empty
                // array a concurrent `close()` leaves behind.
                if candidates != expected && !candidates.isEmpty {
                    observed.record(candidates)
                }
            }
        }

        XCTAssertEqual(observed.tornReads, [], "concurrent lookups must never observe a torn snapshot")

        XCTAssertTrue(reader.loadFile(atPath: good))
        XCTAssertEqual(reader.lookupCandidates(forKey: "苹果", limit: 8), expected)
        reader.close()
    }
}

/// Lock-protected mismatch collector: `XCTAssert` is not safe to call from
/// `DispatchQueue.concurrentPerform` worker threads.
private final class TearingRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var mismatches: [[String]] = []

    func record(_ candidates: [String]) {
        lock.lock()
        defer { lock.unlock() }
        if mismatches.count < 8 {
            mismatches.append(candidates)
        }
    }

    var tornReads: [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return mismatches
    }
}
