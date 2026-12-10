import XCTest

@testable import KeyboardCore

/// PERF-107-IOS17-P1-CACHE-001: readiness fingerprints are stat-keyed, so an
/// unchanged file is hashed once and reused; a changed mtime/size or a bumped
/// deployment generation forces a recompute.
final class RimeT9FingerprintCacheTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rime-fingerprint-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        RimeT9Readiness.resetFingerprintCache()
    }

    override func tearDownWithError() throws {
        RimeT9Readiness.resetFingerprintCache()
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ body: String, to name: String = "t9.schema.yaml") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(body.utf8).write(to: url)
        return url
    }

    func testUnchangedFileIsHashedOnce() throws {
        let url = try write("schema: a")

        let first = RimeT9Readiness.cachedFingerprint(ofFileAt: url)
        let second = RimeT9Readiness.cachedFingerprint(ofFileAt: url)

        XCTAssertEqual(first, second)
        XCTAssertNotNil(first)
        XCTAssertEqual(RimeT9Readiness.fingerprintCacheComputationCount, 1)
    }

    func testSizeChangeRecomputes() throws {
        let url = try write("schema: a")
        XCTAssertNotNil(RimeT9Readiness.cachedFingerprint(ofFileAt: url))

        // The returned URL is asserted by the caller that needs it; here only
        // the rewritten body matters, and warnings-as-errors rejects the unused result.
        _ = try write("schema: a longer body")
        let changed = RimeT9Readiness.cachedFingerprint(ofFileAt: url)

        XCTAssertNotNil(changed)
        XCTAssertEqual(RimeT9Readiness.fingerprintCacheComputationCount, 2)
    }

    func testMtimeChangeRecomputesEvenWithSameSize() throws {
        let url = try write("abcdef")
        XCTAssertNotNil(RimeT9Readiness.cachedFingerprint(ofFileAt: url))

        // Same byte count, newer mtime → cache must miss and rehash.
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 2_000_000_000)],
            ofItemAtPath: url.path
        )
        XCTAssertNotNil(RimeT9Readiness.cachedFingerprint(ofFileAt: url))
        XCTAssertEqual(RimeT9Readiness.fingerprintCacheComputationCount, 2)
    }

    func testGenerationChangeRecomputes() throws {
        let url = try write("schema: a")
        XCTAssertNotNil(RimeT9Readiness.cachedFingerprint(ofFileAt: url, generation: "deploy-1"))
        XCTAssertNotNil(RimeT9Readiness.cachedFingerprint(ofFileAt: url, generation: "deploy-2"))

        XCTAssertEqual(RimeT9Readiness.fingerprintCacheComputationCount, 2)
    }

    func testMissingFileReturnsNilWithoutCachingAHit() {
        let missing = root.appendingPathComponent("absent.yaml")
        XCTAssertNil(RimeT9Readiness.cachedFingerprint(ofFileAt: missing))
        XCTAssertEqual(RimeT9Readiness.fingerprintCacheComputationCount, 0)
    }

    func testResetClearsCacheAndCounter() throws {
        let url = try write("schema: a")
        XCTAssertNotNil(RimeT9Readiness.cachedFingerprint(ofFileAt: url))
        RimeT9Readiness.resetFingerprintCache()
        XCTAssertEqual(RimeT9Readiness.fingerprintCacheComputationCount, 0)
        XCTAssertNotNil(RimeT9Readiness.cachedFingerprint(ofFileAt: url))
        XCTAssertEqual(RimeT9Readiness.fingerprintCacheComputationCount, 1)
    }
}
