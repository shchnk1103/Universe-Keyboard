import Foundation

/// RIME-PERF-107-P6B: optional prebuilt sidecar acceptance for downloaded schemes.
///
/// Source layout follows the P6a packager output: `<sourceRoot>/prebuilt-manifest.json`
/// beside `<sourceRoot>/build/`. At install time `sourceRoot` is the extracted archive
/// root; at deploy time it is the shared data root (only when the sidecar is there).
/// Accepted artifacts are copied into `shared/build/` only. Any mismatch refuses the
/// whole set and leaves every existing compiled artifact untouched (fail closed).
public enum RimePrebuiltSidecarAcceptance {
    public enum Outcome: Equatable, Sendable {
        /// No sidecar at the source root: nothing extra, normal deploy.
        case absent
        /// Verified set copied into `shared/build/`.
        case installed(schemeID: String, artifacts: [String])
        /// Verified set already byte-identical in `shared/build/`; nothing written.
        case alreadyPresent(schemeID: String)
        /// A `user/build/` copy exists and stays authoritative; prebuilt skipped.
        case skippedUserBuild(schemeID: String)
        /// Sidecar present but not accepted; normal on-device deploy proceeds.
        case refused(reason: String)
    }

    static let artifactKinds: [String: String] = [
        ".schema.yaml": "schema",
        ".table.bin": "table",
        ".prism.bin": "prism",
        ".reverse.bin": "reverse",
    ]
    static let requiredKinds: Set<String> = ["schema", "table", "prism"]
    /// Schemas the P6a packager always requires a reverse artifact for.
    static let reverseRequiredSchemaIDs: Set<String> = ["wanxiang_reverse"]

    struct Refusal: Error {
        let reason: String
    }

    @discardableResult
    public static func acceptIfPresent(
        sourceRoot: URL,
        sharedDataURL: URL,
        userDataURL: URL,
        expectations: [RimePrebuiltSchemeExpectation],
        fileManager: FileManager = .default
    ) -> Outcome {
        let manifestURL = sourceRoot.appendingPathComponent(RimePrebuiltToolchain.manifestFileName)
        switch RimePrebuiltFileIO.kind(of: manifestURL, fileManager: fileManager) {
        case .missing:
            return .absent
        case .symlink:
            return .refused(reason: "sidecar is a symlink")
        case .regular:
            break
        case .directory, .other:
            return .refused(reason: "sidecar is not a regular file")
        }

        do {
            let manifest = try decodeManifest(at: manifestURL)
            let expectation = try verifyIdentity(manifest, expectations: expectations)
            let artifacts = try verifyArtifacts(
                manifest, sourceRoot: sourceRoot, fileManager: fileManager)
            try verifySchemaInputs(
                manifest, sharedDataURL: sharedDataURL, fileManager: fileManager)
            if userBuildHasArtifact(artifacts, userDataURL: userDataURL, fileManager: fileManager) {
                return .skippedUserBuild(schemeID: expectation.schemeID)
            }
            let copied = try install(
                artifacts, sharedDataURL: sharedDataURL, fileManager: fileManager)
            let paths = artifacts.map(\.relativePath)
            return copied
                ? .installed(schemeID: expectation.schemeID, artifacts: paths)
                : .alreadyPresent(schemeID: expectation.schemeID)
        } catch let refusal as Refusal {
            return .refused(reason: refusal.reason)
        } catch {
            return .refused(reason: "sidecar unreadable: \(type(of: error))")
        }
    }

    // MARK: - Verification

    static func decodeManifest(at url: URL) throws -> RimePrebuiltManifest {
        let data = try Data(contentsOf: url)
        do {
            return try JSONDecoder().decode(RimePrebuiltManifest.self, from: data)
        } catch {
            throw Refusal(reason: "sidecar is not a valid P6a manifest")
        }
    }

    static func verifyIdentity(
        _ manifest: RimePrebuiltManifest,
        expectations: [RimePrebuiltSchemeExpectation]
    ) throws -> RimePrebuiltSchemeExpectation {
        guard manifest.formatVersion == RimePrebuiltToolchain.manifestFormatVersion else {
            throw Refusal(reason: "formatVersion mismatch")
        }
        guard let expectation = expectations.first(where: { $0.schemeID == manifest.schemeID }) else {
            throw Refusal(reason: "unknown schemeID")
        }
        guard manifest.planRevision == expectation.planRevision else {
            throw Refusal(reason: "planRevision mismatch")
        }
        guard expectation.archiveSHA256s.contains(manifest.archiveSHA256.lowercased()) else {
            throw Refusal(reason: "archiveSHA256 mismatch")
        }
        guard
            manifest.stagedContentSHA256WithLua.lowercased() == expectation.stagedContentSHA256WithLua,
            manifest.stagedContentSHA256WithoutLua.lowercased()
                == expectation.stagedContentSHA256WithoutLua
        else {
            throw Refusal(reason: "stagedContentSHA256 mismatch")
        }
        guard manifest.vendorPin == RimePrebuiltToolchain.vendorPin else {
            throw Refusal(reason: "vendorPin mismatch")
        }
        guard manifest.librimeCommit.lowercased() == RimePrebuiltToolchain.librimeCommit else {
            throw Refusal(reason: "librimeCommit mismatch")
        }
        guard manifest.dartsCellBytes == RimePrebuiltToolchain.dartsCellBytes else {
            throw Refusal(reason: "dartsCellBytes mismatch")
        }
        return expectation
    }

    struct VerifiedArtifact {
        let relativePath: String
        let sourceURL: URL
        let byteCount: Int64
        let sha256: String
    }

    static func classify(_ name: String) -> (schemaID: String, kind: String)? {
        for (suffix, kind) in artifactKinds where name.hasSuffix(suffix) && name.count > suffix.count {
            return (String(name.dropLast(suffix.count)), kind)
        }
        return nil
    }

    static func verifyArtifacts(
        _ manifest: RimePrebuiltManifest,
        sourceRoot: URL,
        fileManager: FileManager
    ) throws -> [VerifiedArtifact] {
        guard !manifest.artifacts.isEmpty else { throw Refusal(reason: "manifest lists no artifacts") }
        let buildURL = sourceRoot.appendingPathComponent("build", isDirectory: true)
        switch RimePrebuiltFileIO.kind(of: buildURL, fileManager: fileManager) {
        case .directory: break
        case .symlink: throw Refusal(reason: "source build directory is a symlink")
        default: throw Refusal(reason: "source build directory missing")
        }

        var verified: [VerifiedArtifact] = []
        var listed = Set<String>()
        var kindsBySchema: [String: Set<String>] = [:]
        for artifact in manifest.artifacts {
            let components = artifact.path.split(separator: "/", omittingEmptySubsequences: false)
            guard RimePrebuiltFileIO.isSafeRelativePath(artifact.path), components.count == 2,
                components[0] == "build", let classified = classify(String(components[1]))
            else {
                throw Refusal(reason: "artifact path is not a direct build/ compiled output")
            }
            guard classified.schemaID == artifact.schemaID, classified.kind == artifact.kind else {
                throw Refusal(reason: "artifact schemaID/kind does not match its path")
            }
            guard listed.insert(artifact.path).inserted else {
                throw Refusal(reason: "duplicate artifact entry")
            }
            let url = sourceRoot.appendingPathComponent(artifact.path)
            switch RimePrebuiltFileIO.kind(of: url, fileManager: fileManager) {
            case .regular: break
            case .symlink: throw Refusal(reason: "artifact is a symlink")
            default: throw Refusal(reason: "artifact missing")
            }
            guard RimePrebuiltFileIO.isSHA256Hex(artifact.sha256.lowercased()) else {
                throw Refusal(reason: "artifact sha256 malformed")
            }
            let digest = try RimePrebuiltFileIO.sha256HexAndByteCount(of: url)
            guard digest.byteCount == artifact.byteCount else {
                throw Refusal(reason: "artifact byte count mismatch")
            }
            guard digest.sha256 == artifact.sha256.lowercased() else {
                throw Refusal(reason: "artifact sha256 mismatch")
            }
            verified.append(
                VerifiedArtifact(
                    relativePath: artifact.path, sourceURL: url,
                    byteCount: artifact.byteCount, sha256: digest.sha256))
            kindsBySchema[artifact.schemaID, default: []].insert(artifact.kind)
        }

        for (schemaID, kinds) in kindsBySchema {
            guard requiredKinds.isSubset(of: kinds) else {
                throw Refusal(reason: "missing required artifact for \(schemaID)")
            }
            if reverseRequiredSchemaIDs.contains(schemaID), !kinds.contains("reverse") {
                throw Refusal(reason: "missing reverse artifact for \(schemaID)")
            }
        }
        if let total = manifest.totalPrebuiltByteCount,
            total != manifest.artifacts.reduce(Int64(0), { $0 + $1.byteCount })
        {
            throw Refusal(reason: "totalPrebuiltByteCount mismatch")
        }

        // Extra compiled outputs in the source build/ that the manifest does not list.
        let names = (try? fileManager.contentsOfDirectory(atPath: buildURL.path)) ?? []
        for name in names where classify(name) != nil && !listed.contains("build/\(name)") {
            throw Refusal(reason: "source build directory has unlisted compiled output")
        }
        return verified.sorted { $0.relativePath < $1.relativePath }
    }

    /// Third binding level: the schema/dict inputs recorded at prebuild time must
    /// still be the bytes installed in shared (overlays such as fuzzy pinyin refuse).
    static func verifySchemaInputs(
        _ manifest: RimePrebuiltManifest,
        sharedDataURL: URL,
        fileManager: FileManager
    ) throws {
        guard !manifest.schemaInputs.isEmpty else { throw Refusal(reason: "schemaInputs missing") }
        for inputs in manifest.schemaInputs {
            guard !inputs.files.isEmpty else { throw Refusal(reason: "schemaInputs entry empty") }
            for file in inputs.files {
                guard RimePrebuiltFileIO.isSafeRelativePath(file.path),
                    !file.path.hasPrefix("build/")
                else {
                    throw Refusal(reason: "schema input path unsafe")
                }
                let url = sharedDataURL.appendingPathComponent(file.path)
                switch RimePrebuiltFileIO.kind(of: url, fileManager: fileManager) {
                case .regular: break
                case .symlink: throw Refusal(reason: "schema input is a symlink")
                default: throw Refusal(reason: "schema input missing in shared")
                }
                let digest = try RimePrebuiltFileIO.sha256HexAndByteCount(of: url)
                guard digest.byteCount == file.byteCount,
                    digest.sha256 == file.sha256.lowercased()
                else {
                    throw Refusal(reason: "schema input hash mismatch")
                }
            }
        }
    }

    static func userBuildHasArtifact(
        _ artifacts: [VerifiedArtifact],
        userDataURL: URL,
        fileManager: FileManager
    ) -> Bool {
        artifacts.contains {
            RimePrebuiltFileIO.kind(
                of: userDataURL.appendingPathComponent($0.relativePath), fileManager: fileManager)
                != .missing
        }
    }

    // MARK: - Install

    /// Copies verified artifacts into `shared/build/`. Every destination that would
    /// change is backed up first; any failure restores the backups, so a partial
    /// prebuilt set never replaces existing compiled outputs. Returns true when at
    /// least one destination changed.
    static func install(
        _ artifacts: [VerifiedArtifact],
        sharedDataURL: URL,
        fileManager: FileManager
    ) throws -> Bool {
        let sharedBuild = sharedDataURL.appendingPathComponent("build", isDirectory: true)
        switch RimePrebuiltFileIO.kind(of: sharedBuild, fileManager: fileManager) {
        case .symlink: throw Refusal(reason: "shared build directory is a symlink")
        case .missing:
            try fileManager.createDirectory(at: sharedBuild, withIntermediateDirectories: true)
        case .directory: break
        case .regular, .other: throw Refusal(reason: "shared build path is not a directory")
        }

        var pending: [VerifiedArtifact] = []
        for artifact in artifacts {
            let destination = sharedDataURL.appendingPathComponent(artifact.relativePath)
            switch RimePrebuiltFileIO.kind(of: destination, fileManager: fileManager) {
            case .missing:
                pending.append(artifact)
            case .regular:
                let digest = try RimePrebuiltFileIO.sha256HexAndByteCount(of: destination)
                if digest.sha256 != artifact.sha256 || digest.byteCount != artifact.byteCount {
                    pending.append(artifact)
                }
            case .symlink:
                throw Refusal(reason: "shared build artifact is a symlink")
            case .directory, .other:
                throw Refusal(reason: "shared build artifact is not a regular file")
            }
        }
        guard !pending.isEmpty else { return false }

        let staging = sharedDataURL.appendingPathComponent(
            ".prebuilt-staging-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        var backups: [(destination: URL, backup: URL?)] = []
        do {
            for (index, artifact) in pending.enumerated() {
                let staged = staging.appendingPathComponent("new-\(index)")
                try fileManager.copyItem(at: artifact.sourceURL, to: staged)
                let digest = try RimePrebuiltFileIO.sha256HexAndByteCount(of: staged)
                guard digest.sha256 == artifact.sha256, digest.byteCount == artifact.byteCount else {
                    throw Refusal(reason: "staged prebuilt copy failed verification")
                }
            }
            for (index, artifact) in pending.enumerated() {
                let destination = sharedDataURL.appendingPathComponent(artifact.relativePath)
                var backup: URL?
                if RimePrebuiltFileIO.kind(of: destination, fileManager: fileManager) == .regular {
                    let backupURL = staging.appendingPathComponent("old-\(index)")
                    try fileManager.copyItem(at: destination, to: backupURL)
                    backup = backupURL
                }
                let staged = staging.appendingPathComponent("new-\(index)")
                if backup != nil {
                    _ = try fileManager.replaceItemAt(destination, withItemAt: staged)
                } else {
                    try fileManager.moveItem(at: staged, to: destination)
                }
                // Record only after the destination changed, so rollback never
                // deletes a pre-existing artifact this loop did not replace.
                backups.append((destination, backup))
                let digest = try RimePrebuiltFileIO.sha256HexAndByteCount(of: destination)
                guard digest.sha256 == artifact.sha256 else {
                    throw Refusal(reason: "installed prebuilt failed verification")
                }
            }
        } catch {
            for entry in backups {
                if let backup = entry.backup {
                    try? fileManager.removeItem(at: entry.destination)
                    try? fileManager.copyItem(at: backup, to: entry.destination)
                } else {
                    try? fileManager.removeItem(at: entry.destination)
                }
            }
            try? fileManager.removeItem(at: staging)
            if let refusal = error as? Refusal { throw refusal }
            throw Refusal(reason: "prebuilt install failed; previous shared/build restored")
        }
        try? fileManager.removeItem(at: staging)
        return true
    }
}
