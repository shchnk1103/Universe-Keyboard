import CryptoKit
import Foundation
import KeyboardCore

/// RIME-PERF-107-SWITCH-SKIP-001 (`P-A`): a stable signature for "this schema
/// is already deployed from exactly these inputs".
///
/// The signature is intentionally fail-closed: any missing receipt, missing
/// compiled artifact or missing derived T9 schema returns `nil`, which the
/// caller treats as "deploy again". It never uses wall-clock time.
public enum RimeDeploymentSignature {
    public static func make(
        sharedDataURL: URL,
        userDataURL: URL,
        schemaID: String,
        optionFingerprint: String,
        fileManager: FileManager = .default
    ) -> String? {
        let rimeRoot = sharedDataURL.deletingLastPathComponent()

        // Built-in resource generation receipt (byte identity).
        guard
            let resourceReceipt = try? Data(
                contentsOf: rimeRoot.appendingPathComponent("builtin-resource-receipt.json")
            ), !resourceReceipt.isEmpty
        else { return nil }
        guard
            let overlayReceipt = try? Data(
                contentsOf: rimeRoot.appendingPathComponent("builtin-overlay-receipt.json")
            ), !overlayReceipt.isEmpty
        else { return nil }

        // Compiled artifacts for this schema must exist.
        guard
            let artifacts = artifactFingerprint(
                schemaID: schemaID,
                roots: [sharedDataURL, userDataURL],
                fileManager: fileManager
            )
        else { return nil }

        // Schema sources feed the compile; if they changed without a deploy the
        // artifacts above are stale, so their bytes are part of the signature.
        let sourceInputs = sourceFingerprint(
            schemaID: schemaID, sharedDataURL: sharedDataURL, fileManager: fileManager)

        // Derived T9 schema is a hard requirement for the T9 family.
        let normalized = RimeSchemeCapabilityMatrix.normalizeSchemaID(schemaID)
        var t9: String?
        if normalized == "luna_pinyin_t9" || schemaID == "luna_pinyin_t9" {
            let derived = sharedDataURL.appendingPathComponent("luna_pinyin_t9.schema.yaml")
            guard let data = try? Data(contentsOf: derived),
                let digest = sha256Hex(data),
                digest == LunaT9SchemaCompatibility.outputSHA256
            else { return nil }
            t9 = "t9:\(LunaT9SchemaCompatibility.outputSHA256)"
        }

        // A receipt digest that cannot be produced must fail closed (nil), never
        // leak an "Optional(...)" debug description into the signature.
        guard
            let resourceDigest = sha256Hex(resourceReceipt),
            let overlayDigest = sha256Hex(overlayReceipt)
        else { return nil }

        let parts = [
            "v1",
            "schema=\(normalized)",
            "resource=\(resourceDigest)",
            "overlay=\(overlayDigest)",
            "artifacts=\(artifacts)",
            "sources=\(sourceInputs ?? "none")",
            "options=\(optionFingerprint)",
            t9 ?? "t9=none",
        ]
        return sha256Hex(Data(parts.joined(separator: "\n").utf8))
    }

    /// SHA-256 over every `build/<schemaID>*` file in the shared and user trees.
    /// `nil` when no compiled artifact is readable.
    static func artifactFingerprint(
        schemaID: String,
        roots: [URL],
        fileManager: FileManager = .default
    ) -> String? {
        let normalized = RimeSchemeCapabilityMatrix.normalizeSchemaID(schemaID)
        var parts: [(String, String)] = []
        for root in roots {
            let build = root.appendingPathComponent("build", isDirectory: true)
            guard
                let entries = try? fileManager.contentsOfDirectory(
                    at: build, includingPropertiesForKeys: [.isRegularFileKey])
            else { continue }
            for url in entries {
                let name = url.lastPathComponent
                guard name.hasPrefix(normalized),
                    (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                    let data = try? Data(contentsOf: url),
                    let digest = sha256Hex(data)
                else { continue }
                parts.append(("\(root.lastPathComponent)/build/\(name)", digest))
            }
        }
        guard !parts.isEmpty else { return nil }
        parts.sort { $0.0 < $1.0 }
        return sha256Hex(Data(parts.map { "\($0.0):\($0.1)" }.joined(separator: ";").utf8))
    }

    /// SHA-256 over the schema/dict sources that feed the compile, when present.
    static func sourceFingerprint(
        schemaID: String,
        sharedDataURL: URL,
        fileManager: FileManager = .default
    ) -> String? {
        let normalized = RimeSchemeCapabilityMatrix.normalizeSchemaID(schemaID)
        let candidates = [
            "\(normalized).schema.yaml",
            "\(normalized).dict.yaml",
        ]
        var parts: [String] = []
        for name in candidates {
            let url = sharedDataURL.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let digest = sha256Hex(data) else {
                continue
            }
            parts.append("\(name):\(digest)")
        }
        guard !parts.isEmpty else { return nil }
        return sha256Hex(Data(parts.joined(separator: ";").utf8))
    }

    static func sha256Hex(_ data: Data) -> String? {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest.isEmpty ? nil : digest
    }
}
