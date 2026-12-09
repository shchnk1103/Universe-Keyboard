import CryptoKit
import Foundation
import XCTest

@testable import RimeBridge

/// RIME-PERF-107-P6B: optional prebuilt sidecar acceptance, `user/build`
/// precedence, fail-closed refusal, and the permanent corrupted-prebuilt guard.
final class RimePrebuiltSidecarAcceptanceTests: XCTestCase {
    private let archiveSHA = String(repeating: "a", count: 64)
    private let stagedWithLua = String(repeating: "b", count: 64)
    private let stagedWithoutLua = String(repeating: "c", count: 64)

    private var expectation: RimePrebuiltSchemeExpectation {
        RimePrebuiltSchemeExpectation(
            schemeID: "rime_ice",
            planRevision: "rime-ice-plan-2",
            archiveSHA256s: [archiveSHA],
            stagedContentSHA256WithLua: stagedWithLua,
            stagedContentSHA256WithoutLua: stagedWithoutLua
        )
    }

    // MARK: - Fixtures

    private struct Fixture {
        let root: URL
        let source: URL
        let shared: URL
        let user: URL
    }

    private func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-prebuilt-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("extract", isDirectory: true)
        let shared = root.appendingPathComponent("Rime/shared", isDirectory: true)
        let user = root.appendingPathComponent("Rime/user", isDirectory: true)
        for url in [source, shared, user] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        // Installed scheme inputs live in shared; the extracted archive carries the same bytes.
        for dir in [source, shared] {
            try write("schema: rime_ice\n", to: dir.appendingPathComponent("rime_ice.schema.yaml"))
            try write("dict: rime_ice\n", to: dir.appendingPathComponent("rime_ice.dict.yaml"))
        }
        return Fixture(root: root, source: source, shared: shared, user: user)
    }

    private func write(_ text: String, to url: URL) throws {
        try write(Data(text.utf8), to: url)
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private let artifactBodies: [(String, String, String)] = [
        ("rime_ice.schema.yaml", "schema", "compiled schema\n"),
        ("rime_ice.table.bin", "table", "TABLE-BYTES"),
        ("rime_ice.prism.bin", "prism", "PRISM-BYTES"),
    ]

    /// Writes a P6a-layout sidecar package into `dir`: `prebuilt-manifest.json` + `build/`.
    @discardableResult
    private func writePackage(
        in dir: URL,
        overrides: [String: Any] = [:],
        artifactBodies: [(String, String, String)]? = nil,
        manifestBodies: [(String, String, String)]? = nil
    ) throws -> [String: Data] {
        let bodies = artifactBodies ?? self.artifactBodies
        let recorded = manifestBodies ?? bodies
        var written: [String: Data] = [:]
        for (name, _, body) in bodies {
            let data = Data(body.utf8)
            try write(data, to: dir.appendingPathComponent("build/\(name)"))
            written["build/\(name)"] = data
        }
        let schemaInput = try Data(contentsOf: dir.appendingPathComponent("rime_ice.schema.yaml"))
        let dictInput = try Data(contentsOf: dir.appendingPathComponent("rime_ice.dict.yaml"))
        var manifest: [String: Any] = [
            "formatVersion": 1,
            "schemeID": "rime_ice",
            "planRevision": "rime-ice-plan-2",
            "archiveSHA256": archiveSHA,
            "stagedContentSHA256WithLua": stagedWithLua,
            "stagedContentSHA256WithoutLua": stagedWithoutLua,
            "librimeCommit": RimePrebuiltToolchain.librimeCommit,
            "marisaVersion": "0.2.6",
            "dartsCellBytes": 4,
            "vendorPin": RimePrebuiltToolchain.vendorPin,
            "schemaInputs": [
                [
                    "schemaID": "rime_ice",
                    "files": [
                        [
                            "path": "rime_ice.schema.yaml", "byteCount": schemaInput.count,
                            "sha256": sha(schemaInput),
                        ],
                        [
                            "path": "rime_ice.dict.yaml", "byteCount": dictInput.count,
                            "sha256": sha(dictInput),
                        ],
                    ],
                ]
            ],
            "artifacts": recorded.map { name, kind, body in
                [
                    "path": "build/\(name)", "byteCount": body.utf8.count, "sha256": sha(Data(body.utf8)),
                    "schemaID": "rime_ice", "kind": kind,
                ] as [String: Any]
            },
            "totalPrebuiltByteCount": recorded.reduce(0) { $0 + $1.2.utf8.count },
        ]
        for (key, value) in overrides { manifest[key] = value }
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        try write(data, to: dir.appendingPathComponent("prebuilt-manifest.json"))
        return written
    }

    private func accept(_ fixture: Fixture, source: URL? = nil) -> RimePrebuiltSidecarAcceptance.Outcome {
        RimePrebuiltSidecarAcceptance.acceptIfPresent(
            sourceRoot: source ?? fixture.source,
            sharedDataURL: fixture.shared,
            userDataURL: fixture.user,
            expectations: [expectation]
        )
    }

    private func contents(_ url: URL) -> Data? {
        try? Data(contentsOf: url)
    }

    // MARK: - Tests

    func testAbsentSidecarDoesNothing() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        XCTAssertEqual(accept(fixture), .absent)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: fixture.shared.appendingPathComponent("build").path))
    }

    func testValidPrebuiltIsInstalledIntoSharedBuildOnly() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let written = try writePackage(in: fixture.source)

        guard case .installed(let schemeID, let artifacts) = accept(fixture) else {
            return XCTFail("valid prebuilt must be installed")
        }
        XCTAssertEqual(schemeID, "rime_ice")
        XCTAssertEqual(artifacts.count, 3)
        for (relative, data) in written {
            XCTAssertEqual(contents(fixture.shared.appendingPathComponent(relative)), data)
            XCTAssertFalse(
                FileManager.default.fileExists(
                    atPath: fixture.user.appendingPathComponent(relative).path),
                "prebuilt must never be written to user/")
        }
        // Second run is idempotent.
        XCTAssertEqual(accept(fixture), .alreadyPresent(schemeID: "rime_ice"))
    }

    func testUserBuildArtifactKeepsPrecedenceAndSkipsPrebuilt() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writePackage(in: fixture.source)
        let userTable = fixture.user.appendingPathComponent("build/rime_ice.table.bin")
        try write("USER-TABLE", to: userTable)

        XCTAssertEqual(accept(fixture), .skippedUserBuild(schemeID: "rime_ice"))
        XCTAssertEqual(contents(userTable), Data("USER-TABLE".utf8))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: fixture.shared.appendingPathComponent("build/rime_ice.table.bin").path),
            "user/build copy is authoritative; prebuilt set is skipped")
    }

    func testIdentityMismatchesAreRefusedWithoutTouchingSharedBuild() throws {
        let cases: [(String, Any)] = [
            ("formatVersion", 2),
            ("planRevision", "rime-ice-plan-1"),
            ("archiveSHA256", String(repeating: "d", count: 64)),
            ("stagedContentSHA256WithLua", String(repeating: "d", count: 64)),
            ("stagedContentSHA256WithoutLua", String(repeating: "d", count: 64)),
            ("vendorPin", "rime-vendor-ios-1.16.1-lua.1"),
            ("dartsCellBytes", 8),
            ("librimeCommit", String(repeating: "0", count: 40)),
        ]
        for (key, value) in cases {
            let fixture = try makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            try writePackage(in: fixture.source, overrides: [key: value])
            let existing = fixture.shared.appendingPathComponent("build/rime_ice.table.bin")
            try write("EXISTING-VALID", to: existing)

            guard case .refused = accept(fixture) else {
                return XCTFail("\(key) mismatch must refuse the prebuilt set")
            }
            XCTAssertEqual(contents(existing), Data("EXISTING-VALID".utf8), "\(key): no deletion")
            XCTAssertFalse(
                FileManager.default.fileExists(
                    atPath: fixture.shared.appendingPathComponent("build/rime_ice.prism.bin").path))
        }
    }

    func testSchemaInputDriftInSharedIsRefused() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writePackage(in: fixture.source)
        try write(
            "schema: rime_ice\n# fuzzy overlay\n",
            to: fixture.shared.appendingPathComponent("rime_ice.schema.yaml"))

        guard case .refused = accept(fixture) else {
            return XCTFail("changed installed schema input must refuse the prebuilt set")
        }
    }

    func testSymlinkedSidecarOrArtifactIsRefused() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writePackage(in: fixture.source)
        let sidecar = fixture.source.appendingPathComponent("prebuilt-manifest.json")
        let real = fixture.root.appendingPathComponent("real-manifest.json")
        try FileManager.default.moveItem(at: sidecar, to: real)
        try FileManager.default.createSymbolicLink(at: sidecar, withDestinationURL: real)
        XCTAssertEqual(accept(fixture), .refused(reason: "sidecar is a symlink"))

        let fixture2 = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture2.root) }
        try writePackage(in: fixture2.source)
        let prism = fixture2.source.appendingPathComponent("build/rime_ice.prism.bin")
        let realPrism = fixture2.root.appendingPathComponent("real-prism.bin")
        try FileManager.default.moveItem(at: prism, to: realPrism)
        try FileManager.default.createSymbolicLink(at: prism, withDestinationURL: realPrism)
        XCTAssertEqual(accept(fixture2), .refused(reason: "artifact is a symlink"))
    }

    /// Permanent regression guard for the silent-stale trap (feasibility §3):
    /// a deliberately corrupted prebuilt artifact must be rejected before use, so
    /// the corrupted bytes never reach `shared/build/` (and thus never candidate
    /// output). An existing valid compiled artifact is preserved.
    func testCorruptedPrebuiltBytesAreRejectedBeforeUse() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // Manifest records the clean bytes; the packaged table is corrupted.
        var corrupted = artifactBodies
        corrupted[1] = ("rime_ice.table.bin", "table", "CORRUPTED-TABLE")
        try writePackage(in: fixture.source, artifactBodies: corrupted, manifestBodies: artifactBodies)
        let existing = fixture.shared.appendingPathComponent("build/rime_ice.table.bin")
        try write("EXISTING-VALID", to: existing)

        guard case .refused(let reason) = accept(fixture) else {
            return XCTFail("corrupted prebuilt must be refused")
        }
        XCTAssertTrue(reason.hasPrefix("artifact "), reason)

        let buildDir = fixture.shared.appendingPathComponent("build")
        let names = try FileManager.default.contentsOfDirectory(atPath: buildDir.path)
        for name in names {
            XCTAssertNotEqual(
                contents(buildDir.appendingPathComponent(name)), Data("CORRUPTED-TABLE".utf8),
                "corrupted prebuilt bytes must never be installed")
        }
        XCTAssertEqual(contents(existing), Data("EXISTING-VALID".utf8))
        XCTAssertFalse(names.contains("rime_ice.prism.bin"), "no partial prebuilt set is installed")
    }

    /// Deploy-time variant: the sidecar sits at the shared root beside the live
    /// `shared/build/`. Corrupted bytes that match neither the manifest are refused
    /// in place (not deleted), and the normal deploy still runs afterwards.
    func testCorruptedPrebuiltAtSharedRootIsRefusedInPlace() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var corrupted = artifactBodies
        corrupted[2] = ("rime_ice.prism.bin", "prism", "CORRUPTED-PRISM")
        try writePackage(in: fixture.shared, artifactBodies: corrupted, manifestBodies: artifactBodies)

        guard case .refused(let reason) = accept(fixture, source: fixture.shared) else {
            return XCTFail("corrupted prebuilt must be refused")
        }
        XCTAssertTrue(reason.hasPrefix("artifact "), reason)
        XCTAssertEqual(
            contents(fixture.shared.appendingPathComponent("build/rime_ice.prism.bin")),
            Data("CORRUPTED-PRISM".utf8),
            "refusal never deletes existing compiled artifacts; normal deploy owns rebuild")
    }

    func testValidPrebuiltAtSharedRootIsAlreadyPresent() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writePackage(in: fixture.shared)
        XCTAssertEqual(accept(fixture, source: fixture.shared), .alreadyPresent(schemeID: "rime_ice"))
    }

    func testUnlistedOrMissingArtifactsAreRefused() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writePackage(in: fixture.source)
        try write("extra", to: fixture.source.appendingPathComponent("build/melt_eng.table.bin"))
        XCTAssertEqual(
            accept(fixture), .refused(reason: "source build directory has unlisted compiled output"))

        let fixture2 = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture2.root) }
        try writePackage(in: fixture2.source, artifactBodies: Array(artifactBodies.prefix(2)))
        XCTAssertEqual(accept(fixture2), .refused(reason: "missing required artifact for rime_ice"))
    }
}
