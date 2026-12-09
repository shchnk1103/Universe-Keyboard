import KeyboardCore
import RimeBridge
import XCTest

@testable import Universe_Keyboard

@MainActor
final class NineKeySmokeFingerprintGateTests: XCTestCase {
    private let schemaID = "wanxiang_t9i"

    override func tearDown() async throws {
        NineKeyPublishSmoke.override = nil
        RimeT9SmokeProbe.selectAndConfirmHook = nil
        try await super.tearDown()
    }

    func testUnchangedGenerationSkipsFamilySmokeAndRestoresReadiness() throws {
        let tree = try makeTree(compiled: .clean, dictBody: "name: wanxiang\n")
        defer { try? FileManager.default.removeItem(at: tree.root) }

        var smokeCount = 0
        NineKeyPublishSmoke.override = { _, _, _, _ in
            smokeCount += 1
            return true
        }
        RimeT9SmokeProbe.selectAndConfirmHook = { _, _, _ in true }

        let manager = SchemaManager(
            settings: tree.settings,
            archiveInstaller: SmokeGateInstaller(directories: tree.directories)
        )

        XCTAssertTrue(
            manager.publishIndependentNineKeyReadiness(
                sharedDataURL: tree.directories.sharedDataURL,
                userDataURL: tree.directories.userDataURL
            )
        )
        XCTAssertEqual(smokeCount, 1)
        XCTAssertEqual(
            T9DeploymentSupport.loadMarker(schemaID: schemaID, settings: tree.settings)?.ready,
            true
        )

        // Simulate deploy invalidate, then republish with unchanged generation.
        T9DeploymentSupport.invalidateAllReadiness(settings: tree.settings)
        XCTAssertNotEqual(
            T9DeploymentSupport.loadMarker(schemaID: schemaID, settings: tree.settings)?.ready,
            true
        )

        smokeCount = 0
        XCTAssertTrue(
            manager.publishIndependentNineKeyReadiness(
                sharedDataURL: tree.directories.sharedDataURL,
                userDataURL: tree.directories.userDataURL
            )
        )
        XCTAssertEqual(smokeCount, 0, "unchanged fingerprint must skip family smoke")
        XCTAssertEqual(
            T9DeploymentSupport.loadMarker(schemaID: schemaID, settings: tree.settings)?.ready,
            true,
            "same generation restores readiness from the prior verify"
        )
    }

    func testChangedDictForcesFamilySmoke() throws {
        let tree = try makeTree(compiled: .clean, dictBody: "name: wanxiang\n")
        defer { try? FileManager.default.removeItem(at: tree.root) }

        var smokeCount = 0
        NineKeyPublishSmoke.override = { _, _, _, _ in
            smokeCount += 1
            return true
        }
        RimeT9SmokeProbe.selectAndConfirmHook = { _, _, _ in true }

        let manager = SchemaManager(
            settings: tree.settings,
            archiveInstaller: SmokeGateInstaller(directories: tree.directories)
        )
        XCTAssertTrue(
            manager.publishIndependentNineKeyReadiness(
                sharedDataURL: tree.directories.sharedDataURL,
                userDataURL: tree.directories.userDataURL
            )
        )
        XCTAssertEqual(smokeCount, 1)

        try "name: wanxiang\n# changed\n".write(
            to: tree.directories.sharedDataURL.appendingPathComponent("wanxiang.dict.yaml"),
            atomically: true,
            encoding: .utf8
        )
        T9DeploymentSupport.invalidateAllReadiness(settings: tree.settings)
        smokeCount = 0
        XCTAssertTrue(
            manager.publishIndependentNineKeyReadiness(
                sharedDataURL: tree.directories.sharedDataURL,
                userDataURL: tree.directories.userDataURL
            )
        )
        XCTAssertEqual(smokeCount, 1, "dict change must force family smoke")
        XCTAssertEqual(
            T9DeploymentSupport.loadMarker(schemaID: schemaID, settings: tree.settings)?.ready,
            true
        )
    }

    func testCorruptedCompiledFailsPublishEvenWhenPreviousFingerprintMatched() throws {
        let tree = try makeTree(compiled: .clean, dictBody: "name: wanxiang\n")
        defer { try? FileManager.default.removeItem(at: tree.root) }

        var smokeCount = 0
        NineKeyPublishSmoke.override = { _, _, _, _ in
            smokeCount += 1
            return true
        }
        RimeT9SmokeProbe.selectAndConfirmHook = { _, _, _ in true }

        let manager = SchemaManager(
            settings: tree.settings,
            archiveInstaller: SmokeGateInstaller(directories: tree.directories)
        )
        XCTAssertTrue(
            manager.publishIndependentNineKeyReadiness(
                sharedDataURL: tree.directories.sharedDataURL,
                userDataURL: tree.directories.userDataURL
            )
        )
        let verifiedFingerprint = try XCTUnwrap(
            NineKeyFamilySmokeFingerprint.fingerprint(
                scheme: try XCTUnwrap(NineKeySchemeRegistry.scheme(schemaID)),
                sharedDataURL: tree.directories.sharedDataURL,
                userDataURL: tree.directories.userDataURL
            )
        )

        // Corrupt compiled schema but plant a receipt that still claims the old fingerprint.
        try """
        engine:
          processors:
            - t9_processor
        """.write(
            to: tree.directories.userDataURL.appendingPathComponent("build/\(schemaID).schema.yaml"),
            atomically: true,
            encoding: .utf8
        )
        NineKeyFamilySmokeFingerprint.recordVerified(
            schemaID: schemaID,
            fingerprint: verifiedFingerprint,
            sharedDataURL: tree.directories.sharedDataURL
        )
        T9DeploymentSupport.invalidateAllReadiness(settings: tree.settings)
        smokeCount = 0

        XCTAssertFalse(
            manager.publishIndependentNineKeyReadiness(
                sharedDataURL: tree.directories.sharedDataURL,
                userDataURL: tree.directories.userDataURL
            ),
            "corrupt compiled artifact must fail publish"
        )
        XCTAssertEqual(smokeCount, 0, "dirty compiled must not be skipped into a fake verify")
        XCTAssertNotEqual(
            T9DeploymentSupport.loadMarker(schemaID: schemaID, settings: tree.settings)?.ready,
            true,
            "readiness must never assert success without a verify on a clean generation"
        )
    }

    func testFailedSmokeNeverWritesReadyMarkerOrReceipt() throws {
        let tree = try makeTree(compiled: .clean, dictBody: "name: wanxiang\n")
        defer { try? FileManager.default.removeItem(at: tree.root) }

        NineKeyPublishSmoke.override = { _, _, _, _ in false }
        let manager = SchemaManager(
            settings: tree.settings,
            archiveInstaller: SmokeGateInstaller(directories: tree.directories)
        )
        XCTAssertFalse(
            manager.publishIndependentNineKeyReadiness(
                sharedDataURL: tree.directories.sharedDataURL,
                userDataURL: tree.directories.userDataURL
            )
        )
        XCTAssertNotEqual(
            T9DeploymentSupport.loadMarker(schemaID: schemaID, settings: tree.settings)?.ready,
            true
        )
        XCTAssertNil(
            NineKeyFamilySmokeFingerprint.loadReceipt(sharedDataURL: tree.directories.sharedDataURL)
                .bySchemaID[schemaID]
        )
    }

    private enum Compiled {
        case clean
    }

    private struct Tree {
        let root: URL
        let directories: SchemaDeploymentDirectories
        let settings: RecordingSettingsStore
    }

    private func makeTree(compiled: Compiled, dictBody: String) throws -> Tree {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-smoke-gate-\(UUID().uuidString)", isDirectory: true)
        let shared = root.appendingPathComponent("shared", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)

        let ready = """
            engine:
              processors:
                - speller
            speller:
              algebra:
                - abbrev/^([A-Z]).+$/$1/
                - abbrev/^([ZCS]H).+$/$1/
                - xlit/ABCDEFGHIJKLMNOPQRSTUVWXYZ/22233344455566677778889999/
            super_replacer:
              rules:
                - option: emoji

            """
        try ready.write(
            to: shared.appendingPathComponent("\(schemaID).schema.yaml"),
            atomically: true,
            encoding: .utf8
        )
        try dictBody.write(
            to: shared.appendingPathComponent("wanxiang.dict.yaml"),
            atomically: true,
            encoding: .utf8
        )
        let build = user.appendingPathComponent("build", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        try "engine:\n  processors:\n    - speller\n".write(
            to: build.appendingPathComponent("\(schemaID).schema.yaml"),
            atomically: true,
            encoding: .utf8
        )
        try Data("prism".utf8).write(to: build.appendingPathComponent("\(schemaID).prism.bin"))
        try Data("table".utf8).write(to: build.appendingPathComponent("\(schemaID).table.bin"))

        let settings = RecordingSettingsStore()
        settings.set(true, forKey: "wanxiang_installed")
        settings.set("luna_pinyin", forKey: "rime_active_schema")
        return Tree(
            root: root,
            directories: SchemaDeploymentDirectories(sharedDataURL: shared, userDataURL: user),
            settings: settings
        )
    }
}

@MainActor
private final class SmokeGateInstaller: SchemaArchiveInstalling {
    let directories: SchemaDeploymentDirectories
    init(directories: SchemaDeploymentDirectories) { self.directories = directories }
    func cachedArchiveURL(for distribution: RimeSchemeDistribution) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(distribution.cachedArchiveFileName)
    }
    func prepareExtractionDirectory(for distribution: RimeSchemeDistribution) throws -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(distribution.extractionDirectoryName)
    }
    func removeTemporaryItem(at url: URL) {}
    func containsInstalledSchema(plan: RimeSchemeInstallationPlan) -> Bool { false }
    func checkDiskSpace(needed: Int64) throws {}
    func installSchemaFiles(from extractDir: URL, plan: RimeSchemeInstallationPlan, luaAvailable: Bool) throws {}
    func createUpgradeCheckpoint(plan: RimeSchemeInstallationPlan, luaAvailable: Bool) throws
        -> SchemaUpgradeCheckpoint?
    { nil }
    func restoreUpgradeCheckpoint(_ checkpoint: SchemaUpgradeCheckpoint) throws {}
    func commitUpgradeCheckpoint(_ checkpoint: SchemaUpgradeCheckpoint) {}
    func stageSchemaUninstall(plan: RimeSchemeInstallationPlan) throws -> SchemaUninstallStaging {
        SchemaUninstallStaging(rootURL: URL(fileURLWithPath: "/tmp/staging"), movedRelativePaths: [])
    }
    func commitSchemaUninstall(_ staging: SchemaUninstallStaging, plan: RimeSchemeInstallationPlan) {}
    func rollbackSchemaUninstall(_ staging: SchemaUninstallStaging) {}
    func clearBuildCache(plan: RimeSchemeInstallationPlan) {}
    func sharedDataDirectoryURL() -> URL? { directories.sharedDataURL }
    func runtimeDirectories() throws -> SchemaDeploymentDirectories { directories }
    func deploymentDirectories(pendingSchemaID: String?) throws -> SchemaDeploymentDirectories { directories }
}
