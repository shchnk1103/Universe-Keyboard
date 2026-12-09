import CryptoKit
import Foundation
import KeyboardCore
import RimeBridge
import XCTest

@testable import Universe_Keyboard

/// RIME-PERF-107-P6B: `NineKeyFamilySmokeFingerprint` binds reverse artifacts,
/// the vendor pin and the plan revision in the existing smoke receipt.
@MainActor
final class NineKeyPrebuiltFingerprintBindingTests: XCTestCase {
    private struct Tree {
        let root: URL
        let shared: URL
        let user: URL
    }

    private func makeTree(schemaID: String) throws -> Tree {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-prebuilt-fp-\(UUID().uuidString)", isDirectory: true)
        let shared = root.appendingPathComponent("shared", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        for url in [shared, user] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try "schema\n".write(
            to: shared.appendingPathComponent("\(schemaID).schema.yaml"), atomically: true, encoding: .utf8)
        let build = shared.appendingPathComponent("build", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        try "compiled\n".write(
            to: build.appendingPathComponent("\(schemaID).schema.yaml"), atomically: true, encoding: .utf8)
        try Data("table".utf8).write(to: build.appendingPathComponent("\(schemaID).table.bin"))
        try Data("prism".utf8).write(to: build.appendingPathComponent("\(schemaID).prism.bin"))
        return Tree(root: root, shared: shared, user: user)
    }

    func testCompiledArtifactNamesIncludeReverse() throws {
        let scheme = try XCTUnwrap(NineKeySchemeRegistry.scheme("t9"))
        XCTAssertEqual(
            NineKeyFamilySmokeFingerprint.compiledArtifactNames(for: scheme),
            [
                "build/t9.schema.yaml", "build/t9.table.bin", "build/t9.prism.bin",
                "build/t9.reverse.bin",
            ])
    }

    func testReverseArtifactChangesFingerprint() throws {
        let scheme = try XCTUnwrap(NineKeySchemeRegistry.scheme("wanxiang_t9i"))
        let tree = try makeTree(schemaID: scheme.schemaID)
        defer { try? FileManager.default.removeItem(at: tree.root) }

        let before = try XCTUnwrap(
            NineKeyFamilySmokeFingerprint.fingerprint(
                scheme: scheme, sharedDataURL: tree.shared, userDataURL: tree.user))
        let reverse = tree.shared.appendingPathComponent("build/\(scheme.schemaID).reverse.bin")
        try Data("reverse-a".utf8).write(to: reverse)
        let withReverse = try XCTUnwrap(
            NineKeyFamilySmokeFingerprint.fingerprint(
                scheme: scheme, sharedDataURL: tree.shared, userDataURL: tree.user))
        XCTAssertNotEqual(before, withReverse, "reverse artifact must be part of the fingerprint")

        try Data("reverse-b".utf8).write(to: reverse)
        let changedReverse = try XCTUnwrap(
            NineKeyFamilySmokeFingerprint.fingerprint(
                scheme: scheme, sharedDataURL: tree.shared, userDataURL: tree.user))
        XCTAssertNotEqual(withReverse, changedReverse)
    }

    func testFingerprintBindsVendorPinAndPlanRevision() throws {
        let scheme = try XCTUnwrap(NineKeySchemeRegistry.scheme("t9"))
        let tree = try makeTree(schemaID: scheme.schemaID)
        defer { try? FileManager.default.removeItem(at: tree.root) }

        XCTAssertEqual(NineKeyFamilySmokeFingerprint.planRevision(for: scheme), "rime-ice-plan-2")
        let wanxiang = try XCTUnwrap(NineKeySchemeRegistry.scheme("wanxiang_t9i"))
        XCTAssertEqual(NineKeyFamilySmokeFingerprint.planRevision(for: wanxiang), "wanxiang-plan-2")
        XCTAssertEqual(RimePrebuiltToolchain.vendorPin, "rime-vendor-ios-1.16.1-lua.1-octagram.1")

        // Reference digest: schema + compiled artifacts + vendor-pin + plan-revision labels.
        var parts: [(String, Data)] = [
            (scheme.schemaFileName, Data("schema\n".utf8)),
            ("build/t9.schema.yaml", Data("compiled\n".utf8)),
            ("build/t9.table.bin", Data("table".utf8)),
            ("build/t9.prism.bin", Data("prism".utf8)),
            ("vendor-pin", Data(RimePrebuiltToolchain.vendorPin.utf8)),
            ("plan-revision", Data("rime-ice-plan-2".utf8)),
        ]
        parts.sort { $0.0 < $1.0 }
        var hasher = SHA256()
        for (path, data) in parts {
            hasher.update(data: Data(path.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: data)
            hasher.update(data: Data([0]))
        }
        let expected = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let actual = NineKeyFamilySmokeFingerprint.fingerprint(
            scheme: scheme, sharedDataURL: tree.shared, userDataURL: tree.user)
        XCTAssertEqual(actual, expected)
    }

    func testCatalogExpectationsMirrorReviewedPins() {
        let expectations = RimePrebuiltCatalogExpectations.all()
        let ice = expectations.first { $0.schemeID == "rime_ice" }
        let wanxiang = expectations.first { $0.schemeID == "wanxiang" }
        XCTAssertEqual(ice?.planRevision, "rime-ice-plan-2")
        XCTAssertEqual(
            ice?.archiveSHA256s, ["675d23b070be00e1b800f9a6db033ef98f4493cd5b568ed8aa3b3541769c46ac"])
        XCTAssertEqual(
            ice?.stagedContentSHA256WithLua,
            "781f61ce95526bf117cc3316dde014b1ab8cd941be9ecbf0c975b2e7a9a57701")
        XCTAssertEqual(wanxiang?.planRevision, "wanxiang-plan-2")
        XCTAssertEqual(wanxiang?.archiveSHA256s.count, 2)
    }
}
