import XCTest

@testable import KeyboardCore

final class RimeIceInventoryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func makeRoot() -> URL {
        let taskScratch = URL(
            fileURLWithPath:
                "/Users/doubleshy0n/.kos-work/Universe-Keyboard/PB-017-ICE-R2-IMPLEMENTATION-001/scratch/test"
        )
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: taskScratch, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: taskScratch) }
        return taskScratch.appendingPathComponent("shared", isDirectory: true)
    }

    private func makeSharedRoot(preset: Bool) throws -> URL {
        let root = makeRoot()
        let directFiles = [
            "rime_ice.schema.yaml",
            "rime_ice.dict.yaml",
            "melt_eng.schema.yaml",
            "melt_eng.dict.yaml",
            "custom_phrase.txt",
        ]
        let directDicts = [
            "cn_dicts/8105.dict.yaml",
            "cn_dicts/base.dict.yaml",
            "cn_dicts/ext.dict.yaml",
            "cn_dicts/others.dict.yaml",
            "cn_dicts/tencent.dict.yaml",
            "en_dicts/en.dict.yaml",
            "en_dicts/en_ext.dict.yaml",
        ]
        for relativePath in directFiles + directDicts {
            let url = root.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try "fixture".write(to: url, atomically: true, encoding: .utf8)
        }
        try "config_version: ice\n".write(
            to: root.appendingPathComponent("default.yaml"),
            atomically: true,
            encoding: .utf8
        )
        if preset {
            try "config_version: ice\n".write(
                to: root.appendingPathComponent("rime_ice_preset.yaml"),
                atomically: true,
                encoding: .utf8
            )
        }
        return root
    }

    func testAllDirectDependenciesAreRequired() {
        XCTAssertEqual(
            Set(RimeIceInventory.directRequiredPaths),
            [
                "rime_ice.schema.yaml", "rime_ice.dict.yaml", "melt_eng.schema.yaml",
                "melt_eng.dict.yaml", "custom_phrase.txt", "default.yaml",
                "cn_dicts/8105.dict.yaml", "cn_dicts/base.dict.yaml", "cn_dicts/ext.dict.yaml",
                "cn_dicts/others.dict.yaml", "cn_dicts/tencent.dict.yaml", "en_dicts/en.dict.yaml",
                "en_dicts/en_ext.dict.yaml",
            ]
        )
    }

    func testInventoryIgnoresPreGeneratedPresetAndRequiresUpstreamDefault() throws {
        let root = try makeSharedRoot(preset: true)
        let result = try RimeIceInventory.validate(sharedRoot: root, fileManager: .default)
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.missingPaths, [])
        XCTAssertEqual(result.generatedPresetPath, "rime_ice_preset.yaml")
        XCTAssertFalse(result.isArtifactIdentityCertified)
    }

    func testInventoryFailsOnEachMissingDirectDependency() throws {
        for missingPath in RimeIceInventory.directRequiredPaths {
            let root = try makeSharedRoot(preset: false)
            try FileManager.default.removeItem(at: root.appendingPathComponent(missingPath))
            let result = try RimeIceInventory.validate(sharedRoot: root, fileManager: .default)
            XCTAssertFalse(result.isComplete, missingPath)
            XCTAssertEqual(result.missingPaths, [missingPath], missingPath)
            XCTAssertFalse(result.isArtifactIdentityCertified)
        }
    }

    func testInventoryTreatsPresetPathAsAFileAndDirectoryAsDirectory() throws {
        let root = try makeSharedRoot(preset: false)
        try FileManager.default.removeItem(at: root.appendingPathComponent("cn_dicts/base.dict.yaml"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("default.yaml"))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("default.yaml"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("rime_ice_preset.yaml"),
            withIntermediateDirectories: true
        )
        let result = try RimeIceInventory.validate(sharedRoot: root, fileManager: .default)
        XCTAssertEqual(
            result.missingPaths,
            ["default.yaml", "cn_dicts/base.dict.yaml"]
        )
    }
}
