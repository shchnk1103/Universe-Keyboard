import CryptoKit
import Foundation
import XCTest

@testable import RimeBridge

/// BUG-106: Extension read-only authorization must accept an intact pre-predict
/// closed set while install stays strict on the current generation.
final class RimePriorGenerationRuntimeAuthorizationTests: XCTestCase {
    func testPriorClosedSetReceiptAuthorizesReadOnlyRuntime() throws {
        let runtime = try Self.seedPriorClosedSetRuntime()
        defer { try? FileManager.default.removeItem(at: runtime.root) }

        let kind = try RimeBuiltinResourceInstaller().validateInstalledRuntimeAuthorization(
            rimeRoot: runtime.rimeRoot,
            userDataURL: runtime.userDir
        )
        XCTAssertEqual(kind, .priorGeneration)
    }

    func testCurrentClosedSetReceiptStillAuthorizesReadOnlyRuntime() throws {
        let runtime = try RimeBuiltinResourceInstallerTests.makeInstalledRuntimeFixture()
        defer { try? FileManager.default.removeItem(at: runtime.root) }
        try Self.writeOverlayReceipt(rimeRoot: runtime.rimeRoot, userDir: runtime.userDir)

        let kind = try RimeBuiltinResourceInstaller().validateInstalledRuntimeAuthorization(
            rimeRoot: runtime.rimeRoot,
            userDataURL: runtime.userDir
        )
        XCTAssertEqual(kind, .currentGeneration)
    }

    func testPriorReceiptWithUnknownPathFailsClosed() throws {
        let runtime = try Self.seedPriorClosedSetRuntime(extraEntryPath: "unexpected.yaml")
        defer { try? FileManager.default.removeItem(at: runtime.root) }
        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateInstalledRuntimeAuthorization(
                rimeRoot: runtime.rimeRoot,
                userDataURL: runtime.userDir
            )
        )
    }

    func testPriorReceiptWithMissingFileFailsClosed() throws {
        let runtime = try Self.seedPriorClosedSetRuntime()
        defer { try? FileManager.default.removeItem(at: runtime.root) }
        try FileManager.default.removeItem(
            at: runtime.sharedRoot.appendingPathComponent("essay.txt")
        )
        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateInstalledRuntimeAuthorization(
                rimeRoot: runtime.rimeRoot,
                userDataURL: runtime.userDir
            )
        )
    }

    func testPriorReceiptWithByteCountDriftFailsClosed() throws {
        let runtime = try Self.seedPriorClosedSetRuntime()
        defer { try? FileManager.default.removeItem(at: runtime.root) }
        try Data("mutated-essay-bytes".utf8).write(
            to: runtime.sharedRoot.appendingPathComponent("essay.txt")
        )
        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateInstalledRuntimeAuthorization(
                rimeRoot: runtime.rimeRoot,
                userDataURL: runtime.userDir
            )
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .byteCountMismatch
            )
        }
    }

    func testPriorReceiptWithBadRoleFailsClosed() throws {
        let runtime = try Self.seedPriorClosedSetRuntime(roleOverride: ["essay.txt": "tampered-role"])
        defer { try? FileManager.default.removeItem(at: runtime.root) }
        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateInstalledRuntimeAuthorization(
                rimeRoot: runtime.rimeRoot,
                userDataURL: runtime.userDir
            )
        )
    }

    func testPriorReceiptWithBrokenManifestSHA256FailsClosed() throws {
        let runtime = try Self.seedPriorClosedSetRuntime(breakManifestSHA256: true)
        defer { try? FileManager.default.removeItem(at: runtime.root) }
        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateInstalledRuntimeAuthorization(
                rimeRoot: runtime.rimeRoot,
                userDataURL: runtime.userDir
            )
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .checksumMismatch
            )
        }
    }

    func testCorruptReceiptFailsClosed() throws {
        let runtime = try Self.seedPriorClosedSetRuntime()
        defer { try? FileManager.default.removeItem(at: runtime.root) }
        try Data("not-json".utf8).write(
            to: runtime.rimeRoot.appendingPathComponent(
                RimeBuiltinResourceInstaller.resourceReceiptFileName
            )
        )
        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateInstalledRuntimeAuthorization(
                rimeRoot: runtime.rimeRoot,
                userDataURL: runtime.userDir
            )
        )
    }

    func testOverlayMismatchFailsClosed() throws {
        let runtime = try Self.seedPriorClosedSetRuntime()
        defer { try? FileManager.default.removeItem(at: runtime.root) }
        try Data("changed-overlay".utf8).write(
            to: runtime.userDir.appendingPathComponent("luna_pinyin.custom.yaml")
        )
        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateInstalledRuntimeAuthorization(
                rimeRoot: runtime.rimeRoot,
                userDataURL: runtime.userDir
            )
        )
    }

    func testInstallPathStillRejectsPriorAsCurrentWithoutSoftMigrateSource() throws {
        let runtime = try Self.seedPriorClosedSetRuntime()
        defer { try? FileManager.default.removeItem(at: runtime.root) }

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateInstalledResources(rimeRoot: runtime.rimeRoot)
        ) { error in
            let installationError = error as? RimeBuiltinResourceInstaller.InstallationError
            XCTAssertTrue(
                installationError == .manifestInvalid
                    || installationError == .resourceSetMismatch,
                "unexpected prior validation error: \(String(describing: error))"
            )
        }
    }

    func testExtensionReadPathNeverInvokesInstallerAPISurface() throws {
        // Architecture assertion: Extension authorization API is distinct from install().
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/RimeBridge")
        let installerSource = try String(
            contentsOf: sourceRoot.appendingPathComponent("RimeBuiltinResourceInstaller.swift"),
            encoding: .utf8
        )
        let runtimeSource = try String(
            contentsOf: sourceRoot.appendingPathComponent(
                "RimeConfigManager+RuntimeDirectories.swift"
            ),
            encoding: .utf8
        )
        XCTAssertTrue(runtimeSource.contains("validateInstalledRuntimeAuthorization("))
        XCTAssertFalse(
            runtimeSource.contains(".install("),
            "Extension runtimeDirectories must not call install()"
        )
        guard let installRange = installerSource.range(of: "public func install(") else {
            return XCTFail("install() missing")
        }
        let installBody = String(installerSource[installRange.lowerBound...])
        let installPrefix = String(installBody.prefix(2500))
        XCTAssertFalse(
            installPrefix.contains("acceptPriorGenerationForReadOnly"),
            "install() must not enable prior-generation acceptance"
        )
        XCTAssertTrue(installerSource.contains("acceptPriorGenerationForReadOnly: true"))
    }
}

extension RimePriorGenerationRuntimeAuthorizationTests {
    struct PriorRuntime {
        let root: URL
        let rimeRoot: URL
        let sharedRoot: URL
        let userDir: URL
        let generationID: String
        let manifestSHA256: String
    }

    static func seedPriorClosedSetRuntime(
        extraEntryPath: String? = nil,
        roleOverride: [String: String] = [:],
        breakManifestSHA256: Bool = false
    ) throws -> PriorRuntime {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "rime-prior-runtime-\(UUID().uuidString)",
            isDirectory: true
        )
        let rimeRoot = root.appendingPathComponent("Rime", isDirectory: true)
        let sharedRoot = rimeRoot.appendingPathComponent("shared", isDirectory: true)
        let userDir = rimeRoot.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)

        var paths = RimeBuiltinResourceInstaller.requiredRelativePaths.subtracting(["predict.db"])
        XCTAssertEqual(paths.count, 26)
        if let extraEntryPath {
            paths.insert(extraEntryPath)
        }

        var entries: [[String: Any]] = []
        var entryHashes: [String: String] = [:]
        for path in paths.sorted() {
            let data = Data("old:\(path)".utf8)
            let url = sharedRoot.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url)
            let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            entryHashes[path] = sha256
            entries.append([
                "path": path,
                "byteCount": data.count,
                "sha256": sha256,
                "role": roleOverride[path] ?? RimeBuiltinResourceInstallerTests.expectedRole(for: path),
            ])
        }

        func input(_ path: String, entryPath: String? = nil) -> [String: Any] {
            [
                "path": path,
                "sha256": entryHashes[entryPath ?? path] ?? String(repeating: "c", count: 64),
            ]
        }

        let generationID = "luna-official-2026-08-31-v3"
        let oldManifest: [String: Any] = [
            "formatVersion": 3,
            "generationID": generationID,
            "sourcePins": [
                "essay": String(repeating: "1", count: 40),
                "lunaPinyin": String(repeating: "2", count: 40),
                "opencc": String(repeating: "3", count: 40),
                "prelude": String(repeating: "4", count: 40),
                "stroke": String(repeating: "5", count: 40),
            ],
            "sourceInputs": [
                "essay": [
                    "repository": "https://github.com/rime/rime-essay.git",
                    "revision": String(repeating: "1", count: 40),
                    "files": [input("essay.txt")],
                ],
                "lunaPinyin": [
                    "repository": "https://github.com/rime/rime-luna-pinyin.git",
                    "revision": String(repeating: "2", count: 40),
                    "files": [
                        input("luna_pinyin.dict.yaml"),
                        input("luna_pinyin.schema.yaml"),
                        input("pinyin.yaml"),
                    ],
                ],
                "opencc": [
                    "repository": "https://github.com/BYVoid/OpenCC.git",
                    "revision": String(repeating: "3", count: 40),
                    "files": [
                        input("data/config/s2t.json", entryPath: "opencc/s2t.json"),
                        input("data/config/t2hk.json", entryPath: "opencc/t2hk.json"),
                        input("data/config/t2s.json", entryPath: "opencc/t2s.json"),
                        input("data/config/t2tw.json", entryPath: "opencc/t2tw.json"),
                        input("data/dictionary/HKVariants.txt"),
                        input("data/dictionary/STCharacters.txt"),
                        input("data/dictionary/STPhrases.txt"),
                        input("data/dictionary/TSCharacters.txt"),
                        input("data/dictionary/TSPhrases.txt"),
                        input("data/dictionary/TWVariants.txt"),
                    ],
                ],
                "prelude": [
                    "repository": "https://github.com/rime/rime-prelude.git",
                    "revision": String(repeating: "4", count: 40),
                    "files": [
                        input("default.yaml"), input("key_bindings.yaml"),
                        input("punctuation.yaml"), input("symbols.yaml"),
                    ],
                ],
                "stroke": [
                    "repository": "https://github.com/rime/rime-stroke.git",
                    "revision": String(repeating: "5", count: 40),
                    "files": [input("stroke.dict.yaml"), input("stroke.schema.yaml")],
                ],
            ],
            "generators": [
                "rimeDeployer": [
                    "version": "fixture",
                    "sha256": String(repeating: "a", count: 64),
                    "sourceRepository": "https://github.com/rime/librime.git",
                    "commandArguments": ["rime-a", "rime-b"].flatMap { run in
                        ["luna_pinyin.schema.yaml", "stroke.schema.yaml"].map { schema in
                            [
                                "fixture-rime-deployer", "--compile",
                                "<work-root>/\(run)/shared/\(schema)",
                                "<work-root>/\(run)/user", "<work-root>/\(run)/shared",
                                "<work-root>/\(run)/staging",
                            ]
                        }
                    },
                ],
                "opencc": [
                    "version": "fixture",
                    "sourceRepository": "https://github.com/BYVoid/OpenCC.git",
                    "sourceRevision": String(repeating: "3", count: 40),
                    "commandArguments": [
                        [
                            "fixture-cmake", "-S", "<pinned-source-root>/OpenCC", "-B",
                            "<work-root>/opencc-a", "-DCMAKE_BUILD_TYPE=Release",
                            "-DBUILD_DOCUMENTATION=OFF", "-DENABLE_GTEST=OFF",
                        ]
                    ],
                ],
            ],
            "toolchain": Dictionary(
                uniqueKeysWithValues: [
                    "bash", "cmake", "cxxCompiler", "generationScript", "openccPython", "python3",
                ].map { key in
                    (
                        key,
                        [
                            "path": "fixture-\(key)",
                            "version": "fixture",
                            "sha256": String(repeating: "d", count: 64),
                        ]
                    )
                }
            ),
            "reproducibility": [
                "hostOSVersion": "fixture-os",
                "hostOSBuild": "fixture-build",
                "hostArchitecture": "fixture-architecture",
                "command":
                    "scripts/generate_builtin_rime_resources.sh <pinned-source-root> <output-root>",
                "digestScope": "payload-tree-excluding-manifest",
                "cleanOutputSHA256A": String(repeating: "b", count: 64),
                "cleanOutputSHA256B": String(repeating: "b", count: 64),
            ],
            "overlayPolicy": [
                "identifier": "universe-luna-overlay-v1",
                "requiredFiles": ["default.custom.yaml", "luna_pinyin.custom.yaml"],
            ],
            "entries": entries,
        ]

        // Decode through Codable then re-hash with sorted JSONEncoder so the
        // receipt matches `validatedResourceReceipt`'s checksum gate.
        let provisional: [String: Any] = [
            "formatVersion": 1,
            "manifestSHA256": String(repeating: "a", count: 64),
            "manifest": oldManifest,
        ]
        let provisionalData = try JSONSerialization.data(
            withJSONObject: provisional,
            options: [.sortedKeys]
        )
        let decoded = try JSONDecoder().decode(
            RimeBuiltinResourceInstaller.ResourceReceipt.self,
            from: provisionalData
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let canonicalManifestData = try encoder.encode(decoded.manifest)
        let oldManifestSHA = SHA256.hash(data: canonicalManifestData)
            .map { String(format: "%02x", $0) }.joined()
        let sealed = RimeBuiltinResourceInstaller.ResourceReceipt(
            formatVersion: 1,
            manifestSHA256: breakManifestSHA256
                ? String(repeating: "f", count: 64)
                : oldManifestSHA,
            manifest: decoded.manifest
        )
        try encoder.encode(sealed).write(
            to: rimeRoot.appendingPathComponent(
                RimeBuiltinResourceInstaller.resourceReceiptFileName
            )
        )

        try writeOverlayReceipt(
            rimeRoot: rimeRoot,
            userDir: userDir,
            generationID: generationID,
            manifestSHA256: oldManifestSHA
        )

        return PriorRuntime(
            root: root,
            rimeRoot: rimeRoot,
            sharedRoot: sharedRoot,
            userDir: userDir,
            generationID: generationID,
            manifestSHA256: oldManifestSHA
        )
    }

    static func writeOverlayReceipt(
        rimeRoot: URL,
        userDir: URL,
        generationID: String? = nil,
        manifestSHA256: String? = nil
    ) throws {
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        let resourceReceiptURL = rimeRoot.appendingPathComponent(
            RimeBuiltinResourceInstaller.resourceReceiptFileName
        )
        let resourceReceipt = try JSONDecoder().decode(
            ResourceReceiptFixture.self,
            from: Data(contentsOf: resourceReceiptURL)
        )
        let resolvedGeneration = generationID ?? resourceReceipt.manifest.generationID
        let resolvedManifestSHA = manifestSHA256 ?? resourceReceipt.manifestSHA256

        var overlayEntries: [[String: Any]] = []
        for path in RimeBuiltinResourceInstaller.requiredOverlayPaths.sorted() {
            let data = Data("overlay:\(path)".utf8)
            try data.write(to: userDir.appendingPathComponent(path))
            overlayEntries.append([
                "path": path,
                "byteCount": data.count,
                "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            ])
        }
        let overlay: [String: Any] = [
            "formatVersion": 1,
            "generationID": resolvedGeneration,
            "manifestSHA256": resolvedManifestSHA,
            "policyIdentifier": "universe-luna-overlay-v1",
            "entries": overlayEntries,
        ]
        try JSONSerialization.data(withJSONObject: overlay, options: [.sortedKeys]).write(
            to: rimeRoot.appendingPathComponent(
                RimeBuiltinResourceInstaller.overlayReceiptFileName
            )
        )
    }

    private struct ResourceReceiptFixture: Decodable {
        struct ManifestFixture: Decodable {
            let generationID: String
        }

        let manifestSHA256: String
        let manifest: ManifestFixture
    }
}
