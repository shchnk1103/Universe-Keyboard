import Foundation
import KeyboardCore
import RimeBridge
import XCTest

@testable import Universe_Keyboard

/// RIME-PERF-107-SWITCH-SKIP-001 (`P-A`): a switch back to an already-deployed,
/// unchanged schema skips the full redeploy; any missing or changed input fails
/// closed to the normal deploy path.
@MainActor
final class SchemaSwitchSkipTests: XCTestCase {

    func testSwitchBackAndForthSkipsWhenSignaturesMatch() async {
        let settings = StubSharedSettingsStore(values: [
            "rime_active_schema": "luna_pinyin",
            "rime_deployed": true,
            "rime_deployed_signature_luna_pinyin": "sig-luna",
            "rime_deployed_signature_rime_ice": "sig-ice",
        ])
        let deployment = StubDeploymentService(succeeded: true)
        let manager = makeManager(settings: settings, deployment: deployment)
        manager.deploymentSignatureProvider = { schemaID in
            schemaID == "rime_ice" ? "sig-ice" : "sig-luna"
        }

        manager.switchToSchema("rime_ice")
        XCTAssertFalse(settings.bool(forKey: "rime_needs_deploy"), "first switch is unchanged")
        XCTAssertTrue(settings.bool(forKey: "rime_deployed"))

        manager.switchToSchema("luna_pinyin")
        XCTAssertFalse(settings.bool(forKey: "rime_needs_deploy"), "A -> B -> A must skip again")
        XCTAssertTrue(settings.bool(forKey: "rime_deployed"))
        XCTAssertEqual(settings.string(forKey: "rime_active_schema"), "luna_pinyin")
        let requestCount = await deployment.requests.count
        XCTAssertEqual(requestCount, 0, "the skip path must not call the deployment service")
    }

    func testChangedSignatureFailsClosedToDeploy() {
        let settings = StubSharedSettingsStore(values: [
            "rime_active_schema": "luna_pinyin",
            "rime_deployed": true,
            "rime_deployed_signature_rime_ice": "stale-signature",
        ])
        let manager = makeManager(settings: settings)
        manager.deploymentSignatureProvider = { _ in "changed-signature" }

        manager.switchToSchema("rime_ice")
        XCTAssertTrue(settings.bool(forKey: "rime_needs_deploy"))
        XCTAssertFalse(settings.bool(forKey: "rime_deployed"))
    }

    func testMissingStoredSignatureFailsClosedToDeploy() {
        let settings = StubSharedSettingsStore(values: [
            "rime_active_schema": "luna_pinyin",
            "rime_deployed": true,
        ])
        let manager = makeManager(settings: settings)
        manager.deploymentSignatureProvider = { _ in "sig-ice" }

        manager.switchToSchema("rime_ice")
        XCTAssertTrue(settings.bool(forKey: "rime_needs_deploy"))
    }

    func testMissingArtifactsFailClosedToDeploy() {
        let settings = StubSharedSettingsStore(values: [
            "rime_active_schema": "luna_pinyin",
            "rime_deployed": true,
            "rime_deployed_signature_rime_ice": "sig-ice",
        ])
        let manager = makeManager(settings: settings)
        manager.deploymentSignatureProvider = { _ in nil }

        manager.switchToSchema("rime_ice")
        XCTAssertTrue(settings.bool(forKey: "rime_needs_deploy"))
    }

    func testNotDeployedFailsClosedToDeploy() {
        let settings = StubSharedSettingsStore(values: [
            "rime_active_schema": "luna_pinyin",
            "rime_deployed": false,
            "rime_deployed_signature_rime_ice": "sig-ice",
        ])
        let manager = makeManager(settings: settings)
        manager.deploymentSignatureProvider = { _ in "sig-ice" }

        manager.switchToSchema("rime_ice")
        XCTAssertTrue(settings.bool(forKey: "rime_needs_deploy"))
    }

    /// The real signature couples receipts, compiled artifacts, schema sources
    /// and user options; each missing or changed input must change or drop it.
    func testRealSignatureReactsToArtifactsOptionsAndOverlays() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "switch-skip-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rimeRoot = root.appendingPathComponent("Rime", isDirectory: true)
        let shared = rimeRoot.appendingPathComponent("shared", isDirectory: true)
        let user = rimeRoot.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(
            at: shared.appendingPathComponent("build"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        try Data("resource".utf8).write(
            to: rimeRoot.appendingPathComponent("builtin-resource-receipt.json"))
        try Data("overlay".utf8).write(
            to: rimeRoot.appendingPathComponent("builtin-overlay-receipt.json"))
        try Data("artifacts".utf8).write(
            to: shared.appendingPathComponent("build/luna_pinyin.table.bin"))
        try Data("schema".utf8).write(
            to: shared.appendingPathComponent("luna_pinyin.schema.yaml"))

        let baseline = RimeDeploymentSignature.make(
            sharedDataURL: shared, userDataURL: user,
            schemaID: "luna_pinyin", optionFingerprint: "fuzzy=0")
        XCTAssertNotNil(baseline)

        let optionChanged = RimeDeploymentSignature.make(
            sharedDataURL: shared, userDataURL: user,
            schemaID: "luna_pinyin", optionFingerprint: "fuzzy=1")
        XCTAssertNotEqual(baseline, optionChanged, "user options must change the signature")

        try Data("overlay-edited".utf8).write(
            to: rimeRoot.appendingPathComponent("builtin-overlay-receipt.json"))
        let overlayChanged = RimeDeploymentSignature.make(
            sharedDataURL: shared, userDataURL: user,
            schemaID: "luna_pinyin", optionFingerprint: "fuzzy=0")
        XCTAssertNotEqual(baseline, overlayChanged, "overlay drift must change the signature")

        try FileManager.default.removeItem(
            at: shared.appendingPathComponent("build/luna_pinyin.table.bin"))
        XCTAssertNil(
            RimeDeploymentSignature.make(
                sharedDataURL: shared, userDataURL: user,
                schemaID: "luna_pinyin", optionFingerprint: "fuzzy=0"),
            "missing compiled artifacts must fail closed")
    }

    private func makeManager(
        settings: StubSharedSettingsStore,
        deployment: StubDeploymentService = StubDeploymentService(succeeded: true)
    ) -> SchemaManager {
        SchemaManager(
            settings: settings,
            deliveryDiagnostics: RecordingDeliveryDiagnostics(),
            archiveInstaller: StubSchemaArchiveInstaller(),
            deploymentService: deployment
        )
    }
}
