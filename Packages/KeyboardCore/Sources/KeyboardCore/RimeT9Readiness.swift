import CryptoKit
import Foundation
import os

/// Versioned T9 readiness marker written only by the main App after install/deploy/verify.
public struct RimeT9ReadinessMarker: Codable, Sendable, Equatable {
    public var ready: Bool
    public var compatibilityVersion: String
    public var resourceFingerprint: String
    public var upstreamSchemaVersion: String?

    public init(
        ready: Bool,
        compatibilityVersion: String,
        resourceFingerprint: String,
        upstreamSchemaVersion: String? = nil
    ) {
        self.ready = ready
        self.compatibilityVersion = compatibilityVersion
        self.resourceFingerprint = resourceFingerprint
        self.upstreamSchemaVersion = upstreamSchemaVersion
    }
}

public enum RimeT9Readiness {
    /// Bump when compatibility patch rules or required digit algebra change.
    /// v2: strip T9 hot-path force_gc translator; re-apply after every full deploy.
    public static let currentCompatibilityVersion = "2"

    public enum SettingsKey {
        /// JSON-encoded `RimeT9ReadinessMarker` (preferred).
        public static let marker = "rime_t9_readiness_marker"
        /// Legacy single boolean — treated as unmatched without fingerprint.
        public static let legacyReady = "rime_t9_ready"
    }

    /// PERF-106-PHASE2-001 (item 3): snapshot variant — same decoding rules,
    /// reads the in-memory copy instead of the App Group defaults.
    public static func load(from snapshot: SettingsSnapshot?) -> RimeT9ReadinessMarker? {
        guard let snapshot else { return nil }
        if let data = snapshot.data(forKey: SettingsKey.marker),
            let marker = try? JSONDecoder().decode(RimeT9ReadinessMarker.self, from: data)
        {
            return marker
        }
        return nil
    }

    public static func load(from defaults: UserDefaults?) -> RimeT9ReadinessMarker? {
        guard let defaults else { return nil }
        if let data = defaults.data(forKey: SettingsKey.marker),
            let marker = try? JSONDecoder().decode(RimeT9ReadinessMarker.self, from: data)
        {
            return marker
        }
        // Legacy boolean alone cannot prove which resources were verified.
        return nil
    }

    public static func save(_ marker: RimeT9ReadinessMarker, to defaults: UserDefaults?) {
        guard let defaults else { return }
        if let data = try? JSONEncoder().encode(marker) {
            defaults.set(data, forKey: SettingsKey.marker)
        }
        // Keep legacy key aligned for simple diagnostics; resolver ignores it alone.
        defaults.set(marker.ready, forKey: SettingsKey.legacyReady)
    }

    public static func invalidate(in defaults: UserDefaults?) {
        guard let defaults else { return }
        let cleared = RimeT9ReadinessMarker(
            ready: false,
            compatibilityVersion: currentCompatibilityVersion,
            resourceFingerprint: ""
        )
        save(cleared, to: defaults)
    }

    /// Readiness matches only when ready, version equals current contract, and fingerprint matches on-disk resources.
    public static func isMatched(
        marker: RimeT9ReadinessMarker?,
        onDiskFingerprint: String?,
        compatibilityVersion: String = currentCompatibilityVersion
    ) -> Bool {
        guard let marker, marker.ready else { return false }
        guard marker.compatibilityVersion == compatibilityVersion else { return false }
        guard !marker.resourceFingerprint.isEmpty else { return false }
        guard let onDiskFingerprint, !onDiskFingerprint.isEmpty else { return false }
        return marker.resourceFingerprint == onDiskFingerprint
    }

    public static func fingerprint(ofCompatibleSchemaUTF8 schemaUTF8: String) -> String {
        sha256Hex(Data(schemaUTF8.utf8))
    }

    public static func fingerprint(ofFileAt url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return sha256Hex(data)
    }

    // MARK: - Stat-keyed fingerprint cache (PERF-107-IOS17-P1-CACHE-001)

    /// A readiness fingerprint depends only on a file's bytes. Recomputing the
    /// full SHA-256 on every appearance (viewDidLoad, viewWillAppear, quick
    /// menu) is pure waste when the file did not move. The cache keyed on
    /// (path, mtime, size, generation) returns the previous hash for an
    /// unchanged file and recomputes when the file changes or a deployment
    /// bumps `generation`.
    struct FingerprintCacheKey: Hashable {
        let path: String
        let modificationMillis: Int64
        let size: Int64
        let generation: String
    }

    /// Bounded store so a long-lived extension cannot grow the cache without
    /// limit across many redeploys.
    private static let fingerprintCacheLimit = 64
    private struct FingerprintCacheState: Sendable {
        var values: [FingerprintCacheKey: String] = [:]
        /// Insertion order for eviction (oldest first).
        var order: [FingerprintCacheKey] = []
    }
    private static let fingerprintCache = OSAllocatedUnfairLock<FingerprintCacheState>(
        initialState: FingerprintCacheState()
    )
    private static let fingerprintCacheComputations = OSAllocatedUnfairLock<Int>(initialState: 0)

    /// Number of full SHA-256 computations performed since the last reset
    /// (test visibility).
    public static var fingerprintCacheComputationCount: Int {
        fingerprintCacheComputations.withLock { $0 }
    }

    /// Clears the cache and its counter (tests and redeploy hooks).
    public static func resetFingerprintCache() {
        fingerprintCache.withLock { $0 = FingerprintCacheState() }
        fingerprintCacheComputations.withLock { $0 = 0 }
    }

    /// Stat-keyed replacement for `fingerprint(ofFileAt:)`. Returns the cached
    /// hash when (path, mtime, size, generation) is unchanged, otherwise reads
    /// the file and stores the result.
    public static func cachedFingerprint(ofFileAt url: URL, generation: String = "") -> String? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let modificationMillis: Int64 = {
            guard let date = attributes?[.modificationDate] as? Date else { return 0 }
            return Int64(date.timeIntervalSince1970 * 1000)
        }()
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
        let key = FingerprintCacheKey(
            path: url.path,
            modificationMillis: modificationMillis,
            size: size,
            generation: generation
        )
        if let cached = fingerprintCache.withLock({ $0.values[key] }) {
            return cached
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let hash = sha256Hex(data)
        fingerprintCacheComputations.withLock { $0 += 1 }
        fingerprintCache.withLock { state in
            if state.values[key] == nil {
                state.values[key] = hash
                state.order.append(key)
                while state.order.count > fingerprintCacheLimit {
                    let evicted = state.order.removeFirst()
                    state.values[evicted] = nil
                }
            }
        }
        return hash
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
