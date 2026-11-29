import Foundation

/// Presence-only inventory for the Rime Ice R2 direct dependency closure.
///
/// The direct set excludes plan-admitted extras such as `radical_pinyin`,
/// `symbols_v`, `symbols_caps_v`, `t9.schema.yaml`, and whole `lua` / `opencc`.
/// It includes upstream `default.yaml` because `rime_ice_preset.yaml` is not a
/// raw-archive input: the adapter generates it after extraction.
public enum RimeIceInventory {
    public static let directRequiredPaths: [String] = [
        "rime_ice.schema.yaml",
        "rime_ice.dict.yaml",
        "melt_eng.schema.yaml",
        "melt_eng.dict.yaml",
        "custom_phrase.txt",
        "default.yaml",
        "cn_dicts/8105.dict.yaml",
        "cn_dicts/base.dict.yaml",
        "cn_dicts/ext.dict.yaml",
        "cn_dicts/others.dict.yaml",
        "cn_dicts/tencent.dict.yaml",
        "en_dicts/en.dict.yaml",
        "en_dicts/en_ext.dict.yaml",
    ]

    public static let generatedPresetPath = "rime_ice_preset.yaml"

    public struct InventoryResult: Equatable, Sendable {
        public let missingPaths: [String]
        public let isComplete: Bool
        public let generatedPresetPath: String?
        public let isArtifactIdentityCertified: Bool

        init(missingPaths: [String]) {
            self.missingPaths = missingPaths
            self.isComplete = missingPaths.isEmpty
            self.generatedPresetPath = RimeIceInventory.generatedPresetPath
            self.isArtifactIdentityCertified = false
        }
    }

    public enum InventoryError: Error, Equatable, Sendable {
        case outsideSharedRoot
        case notADirectory
    }

    public static func validate(
        sharedRoot: URL,
        fileManager: FileManager = .default
    ) throws -> InventoryResult {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sharedRoot.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            throw InventoryError.notADirectory
        }

        var missingPaths: [String] = []
        for relativePath in directRequiredPaths {
            let url = sharedRoot.appendingPathComponent(relativePath)
            var pathIsDirectory: ObjCBool = false
            let exists = fileManager.fileExists(atPath: url.path, isDirectory: &pathIsDirectory)
            let isExpectedFile = exists && !pathIsDirectory.boolValue
            if !isExpectedFile {
                missingPaths.append(relativePath)
            }
        }

        return InventoryResult(missingPaths: missingPaths)
    }
}
