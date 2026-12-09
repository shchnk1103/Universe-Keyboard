import CryptoKit
import Foundation

/// RIME-PERF-107-P6B: toolchain pins bound into the runtime family fingerprint
/// and checked against the optional `prebuilt-manifest.json` sidecar.
///
/// Mirrors `scripts/scheme_prebuilt_pins.py` (P6a). The vendor pin string is the
/// one named by the P6b package and the U2 feasibility spec §3.
public enum RimePrebuiltToolchain {
    public static let vendorPin = "rime-vendor-ios-1.16.1-lua.1-octagram.1"
    public static let librimeCommit = "1300e568967feeeedd72028c7cb5ef9151f7fb37"
    public static let dartsCellBytes = 4
    public static let manifestFormatVersion = 1
    public static let manifestFileName = "prebuilt-manifest.json"
}

/// Reviewed identity of one downloadable scheme, supplied by the App catalog.
public struct RimePrebuiltSchemeExpectation: Equatable, Sendable {
    public let schemeID: String
    public let planRevision: String
    /// Every pinned source-variant archive digest (lowercase hex).
    public let archiveSHA256s: Set<String>
    public let stagedContentSHA256WithLua: String
    public let stagedContentSHA256WithoutLua: String

    public init(
        schemeID: String,
        planRevision: String,
        archiveSHA256s: Set<String>,
        stagedContentSHA256WithLua: String,
        stagedContentSHA256WithoutLua: String
    ) {
        self.schemeID = schemeID
        self.planRevision = planRevision
        self.archiveSHA256s = Set(archiveSHA256s.map { $0.lowercased() })
        self.stagedContentSHA256WithLua = stagedContentSHA256WithLua.lowercased()
        self.stagedContentSHA256WithoutLua = stagedContentSHA256WithoutLua.lowercased()
    }
}

/// Decoded P6a sidecar. Unknown keys are ignored; every required key must exist.
struct RimePrebuiltManifest: Decodable, Sendable {
    struct FileRecord: Decodable, Sendable {
        let path: String
        let byteCount: Int64
        let sha256: String
    }

    struct Artifact: Decodable, Sendable {
        let path: String
        let byteCount: Int64
        let sha256: String
        let schemaID: String
        let kind: String
    }

    struct SchemaInputs: Decodable, Sendable {
        let schemaID: String
        let files: [FileRecord]
    }

    let formatVersion: Int
    let schemeID: String
    let planRevision: String
    let archiveSHA256: String
    let stagedContentSHA256WithLua: String
    let stagedContentSHA256WithoutLua: String
    let librimeCommit: String
    let marisaVersion: String
    let dartsCellBytes: Int
    let vendorPin: String
    let schemaInputs: [SchemaInputs]
    let artifacts: [Artifact]
    let totalPrebuiltByteCount: Int64?
}

/// Symlink-refusing file helpers shared by sidecar verification and install.
enum RimePrebuiltFileIO {
    enum Kind: Equatable {
        case missing
        case regular
        case directory
        case symlink
        case other
    }

    static func kind(of url: URL, fileManager: FileManager) -> Kind {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
            let type = attributes[.type] as? FileAttributeType
        else { return .missing }
        switch type {
        case .typeRegular: return .regular
        case .typeDirectory: return .directory
        case .typeSymbolicLink: return .symlink
        default: return .other
        }
    }

    static func sha256HexAndByteCount(of url: URL) throws -> (sha256: String, byteCount: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var count: Int64 = 0
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
            count += Int64(chunk.count)
        }
        return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), count)
    }

    static func isSHA256Hex(_ value: String) -> Bool {
        value.count == 64
            && value.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// Relative POSIX path that cannot escape its root: no empty, `.` or `..`
    /// components, no leading `/`, no backslash.
    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}

extension RimePrebuiltSidecarAcceptance {
    /// Content-free outcome text for deployment logs.
    public static func logText(_ outcome: Outcome) -> String {
        switch outcome {
        case .absent: return "absent"
        case .installed(let schemeID, let artifacts):
            return "installed scheme=\(schemeID) artifacts=\(artifacts.count)"
        case .alreadyPresent(let schemeID): return "already_present scheme=\(schemeID)"
        case .skippedUserBuild(let schemeID): return "skipped_user_build scheme=\(schemeID)"
        case .refused(let reason): return "refused reason=\(reason)"
        }
    }
}
