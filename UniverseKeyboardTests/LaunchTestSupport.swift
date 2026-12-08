import Foundation
import KeyboardCore
import RimeBridge
import XCTest

@testable import Universe_Keyboard

/// In-memory shared settings used by the launch fixture tests.
///
/// The App Group is not entitled on the XCTest host, so every launch test injects this
/// double instead of touching `UserDefaults(suiteName:)`.
@MainActor
final class LaunchTestSettingsStore: SharedSettingsStoring, RimeSettingsPersisting {
    private var values: [String: Any]

    init(values: [String: Any] = [:]) {
        self.values = values
    }

    func string(forKey key: String) -> String? { values[key] as? String }
    func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func hasValue(forKey key: String) -> Bool { values[key] != nil }
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values.removeValue(forKey: key) }
    func synchronize() {}
}

nonisolated struct LaunchTestSourceSelector: SchemaSourceSelecting {
    func selectSource(
        from variants: [RimeSchemeSourceVariant],
        preferredSourceID: String?
    ) async throws -> RimeSchemeSourceVariant {
        if let preferredSourceID, let preferred = variants.first(where: { $0.id == preferredSourceID }) {
            return preferred
        }
        guard let first = variants.first else { throw DownloadError.allSourcesUnavailable }
        return first
    }
}

nonisolated struct LaunchTestArchiveDownloader: SchemaArchiveDownloading {
    func downloadArchive(
        from source: RimeSchemeSourceVariant,
        operationID: UUID,
        attemptID: UUID,
        onProgress: (@Sendable (Double?) -> Void)?
    ) async throws -> DownloadedSchemaArchive {
        onProgress?(1)
        return DownloadedSchemaArchive(
            localURL: URL(fileURLWithPath: "/tmp/\(UUID().uuidString).zip"),
            expectedContentLength: source.expectedByteCount,
            operationID: operationID,
            attemptID: attemptID,
            sourceID: source.id,
            artifactID: UUID(),
            finalHost: source.downloadURL.host ?? "github.com"
        )
    }
}

/// Installer double. Deployment directories are synthetic and the real staging/hashing
/// transaction never runs, so a launch fixture stays fast and entitlement free.
@MainActor
final class LaunchTestArchiveInstaller: SchemaArchiveInstalling {
    /// Simulates a damaged signed resource closure, which makes the real
    /// `prepareDirectories` throw before anything is written to the container.
    let failsDeploymentDirectories: Bool

    init(failsDeploymentDirectories: Bool = false) {
        self.failsDeploymentDirectories = failsDeploymentDirectories
    }

    func cachedArchiveURL(for distribution: RimeSchemeDistribution) -> URL {
        URL(fileURLWithPath: "/tmp/\(distribution.cachedArchiveFileName)")
    }
    func prepareExtractionDirectory(for distribution: RimeSchemeDistribution) throws -> URL {
        URL(fileURLWithPath: "/tmp/\(distribution.extractionDirectoryName)")
    }
    func removeTemporaryItem(at url: URL) {}
    func containsInstalledSchema(plan: RimeSchemeInstallationPlan) -> Bool { false }
    func checkDiskSpace(needed: Int64) throws {}
    func installSchemaFiles(from extractDir: URL, plan: RimeSchemeInstallationPlan, luaAvailable: Bool) throws {}
    func createUpgradeCheckpoint(plan: RimeSchemeInstallationPlan, luaAvailable: Bool) throws
        -> SchemaUpgradeCheckpoint?
    {
        nil
    }
    func restoreUpgradeCheckpoint(_ checkpoint: SchemaUpgradeCheckpoint) throws {}
    func commitUpgradeCheckpoint(_ checkpoint: SchemaUpgradeCheckpoint) {}
    func stageSchemaUninstall(plan: RimeSchemeInstallationPlan) throws -> SchemaUninstallStaging {
        SchemaUninstallStaging(rootURL: URL(fileURLWithPath: "/tmp/staging"), movedRelativePaths: [])
    }
    func commitSchemaUninstall(_ staging: SchemaUninstallStaging, plan: RimeSchemeInstallationPlan) {}
    func rollbackSchemaUninstall(_ staging: SchemaUninstallStaging) throws {}
    func clearBuildCache(plan: RimeSchemeInstallationPlan) {}
    func sharedDataDirectoryURL() -> URL? { URL(fileURLWithPath: "/tmp/shared") }
    func runtimeDirectories() throws -> SchemaDeploymentDirectories {
        SchemaDeploymentDirectories(
            sharedDataURL: URL(fileURLWithPath: "/tmp/shared"),
            userDataURL: URL(fileURLWithPath: "/tmp/user")
        )
    }
    func deploymentDirectories(pendingSchemaID: String?) throws -> SchemaDeploymentDirectories {
        guard !failsDeploymentDirectories else {
            throw RimeBuiltinResourceInstaller.InstallationError.manifestMissing
        }
        return SchemaDeploymentDirectories(
            sharedDataURL: URL(fileURLWithPath: "/tmp/shared"),
            userDataURL: URL(fileURLWithPath: "/tmp/user")
        )
    }
}

/// Counts deployment requests so a test can assert that no automatic attempt was issued.
actor LaunchTestDeploymentService: RimeDeploymentServicing {
    private let succeeded: Bool
    private(set) var requests: [RimeDeploymentRequest] = []

    init(succeeded: Bool) {
        self.succeeded = succeeded
    }

    func deploy(_ request: RimeDeploymentRequest) async throws -> RimeDeploymentResult {
        requests.append(request)
        return RimeDeploymentResult(
            succeeded: succeeded,
            diagnosticMessage: "launch-test",
            librimeVersion: succeeded ? "test-librime" : nil,
            runtimeSmokePassed: succeeded ? true : nil
        )
    }

    func requestCount() -> Int { requests.count }
}

/// Builds a store whose App-Group surface is entirely injected.
@MainActor
func makeLaunchTestStore(
    settings: LaunchTestSettingsStore,
    persistence: any RimeSettingsPersisting,
    deploymentService: LaunchTestDeploymentService,
    buildIdentifier: String,
    archiveInstaller: LaunchTestArchiveInstaller = LaunchTestArchiveInstaller()
) -> RimeSettingsStore {
    RimeSettingsStore(
        schemaManager: SchemaManager(
            settings: settings,
            sourceSelector: LaunchTestSourceSelector(),
            archiveDownloader: LaunchTestArchiveDownloader(),
            archiveInstaller: archiveInstaller,
            deploymentService: deploymentService
        ),
        persistence: persistence,
        buildIdentifier: buildIdentifier
    )
}
