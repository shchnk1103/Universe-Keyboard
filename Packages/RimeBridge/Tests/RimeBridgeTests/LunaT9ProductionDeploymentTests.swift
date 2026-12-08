import CryptoKit
import Foundation
import KeyboardCore
import RimeBridgeObjC
import XCTest

@testable import RimeBridge

final class LunaT9ProductionDeploymentTests: XCTestCase {
    private var repository: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    override func tearDown() {
        LunaT9ProductionDeploymentSupport.debugInjection = nil
        RimeT9SmokeProbe.selectAndConfirmHook = nil
        super.tearDown()
    }

    func testInstallerCallbackMaterializesFrozenSchemaAndOverlay() throws {
        XCTAssertNil(RimeT9SmokeProbe.selectAndConfirmHook)
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        _ = try RimeBuiltinResourceInstaller().install(
            sourceRoot: scene.source,
            rimeRoot: scene.rimeRoot,
            afterInstallingResources: {
                try LunaT9ProductionDeploymentSupport.commitInInstallerCallback(
                    defaults: scene.defaults,
                    rimeRoot: scene.rimeRoot
                )
            }
        )
        let derived = scene.rimeRoot.appendingPathComponent("shared/luna_pinyin_t9.schema.yaml")
        let bytes = try Data(contentsOf: derived)
        XCTAssertEqual(sha(bytes), LunaT9SchemaCompatibility.outputSHA256)
        let overlay = try String(
            contentsOf: scene.rimeRoot.appendingPathComponent("user/luna_pinyin_t9.custom.yaml"),
            encoding: .utf8)
        XCTAssertTrue(overlay.contains("enable_user_dict"))
        let defaults = try String(
            contentsOf: scene.rimeRoot.appendingPathComponent("user/default.custom.yaml"),
            encoding: .utf8)
        XCTAssertTrue(defaults.contains("luna_pinyin_t9"))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: scene.rimeRoot.appendingPathComponent(
                    RimeBuiltinResourceInstaller.overlayReceiptFileName
                ).path))
        try deployAndSmoke(scene)
    }

    func testSyncFailureRestoresPreviousDerivedBytes() throws {
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        _ = try RimeBuiltinResourceInstaller().install(
            sourceRoot: scene.source,
            rimeRoot: scene.rimeRoot,
            afterInstallingResources: {
                try LunaT9ProductionDeploymentSupport.commitInInstallerCallback(
                    defaults: scene.defaults, rimeRoot: scene.rimeRoot)
            }
        )
        let derived = scene.rimeRoot.appendingPathComponent("shared/luna_pinyin_t9.schema.yaml")
        let original = try Data(contentsOf: derived)
        LunaT9ProductionDeploymentSupport.debugInjection = { point in
            if point == .overlayReplace { throw LunaT9ProductionDeploymentSupport.ProductionError(message: "inject") }
        }
        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().install(
                sourceRoot: scene.source,
                rimeRoot: scene.rimeRoot,
                afterInstallingResources: {
                    try LunaT9ProductionDeploymentSupport.commitInInstallerCallback(
                        defaults: scene.defaults, rimeRoot: scene.rimeRoot)
                }
            )
        )
        XCTAssertEqual(try Data(contentsOf: derived), original)
    }

    func testSHAMismatchRejectsEnableWithoutWriting() throws {
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        let shared = scene.rimeRoot.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let derived = shared.appendingPathComponent("luna_pinyin_t9.schema.yaml")
        try Data("not-the-schema".utf8).write(to: derived)
        XCTAssertThrowsError(
            try LunaT9ProductionDeploymentSupport.validateSourceBeforeEnable(sharedDataURL: shared)
        ) { error in
            let text = String(describing: error)
            XCTAssertTrue(text.contains("expected"))
            XCTAssertTrue(text.contains("actual"))
        }
        XCTAssertEqual(try Data(contentsOf: derived), Data("not-the-schema".utf8))
    }

    func testEachInjectionPointFailsAndRestoresLetterSchema() throws {
        let points = LunaT9DeploymentSupport.Point.allCases
        XCTAssertEqual(points.count, 15)
        let restorePoints: Set<LunaT9DeploymentSupport.Point> = [.restoreSource, .restoreOverlay, .restoreResources]
        for point in points {
            let scene = try makeScene()
            defer { try? FileManager.default.removeItem(at: scene.root) }
            let build = scene.rimeRoot.appendingPathComponent("shared/build", isDirectory: true)
            try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
            try Data("stale".utf8).write(to: build.appendingPathComponent("luna_pinyin_t9.schema.yaml"))
            try Data("keep".utf8).write(to: build.appendingPathComponent("luna_pinyin.schema.yaml"))
            let started = Date()
            LunaT9ProductionDeploymentSupport.debugInjection = { hit in
                if hit == point { throw LunaT9ProductionDeploymentSupport.ProductionError(message: hit.rawValue) }
                if restorePoints.contains(point), hit == .sourceReplace {
                    throw LunaT9ProductionDeploymentSupport.ProductionError(message: "forward")
                }
            }
            XCTAssertThrowsError(
                try RimeBuiltinResourceInstaller().install(
                    sourceRoot: scene.source,
                    rimeRoot: scene.rimeRoot,
                    afterInstallingResources: {
                        try LunaT9ProductionDeploymentSupport.commitInInstallerCallback(
                            defaults: scene.defaults, rimeRoot: scene.rimeRoot)
                    }
                ),
                "point \(point.rawValue)"
            )
            let unavailableMs = Int(Date().timeIntervalSince(started) * 1000)
            let derived = scene.rimeRoot.appendingPathComponent("shared/luna_pinyin_t9.schema.yaml")
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: derived.path),
                "fresh deploy must not leave derived schema after \(point.rawValue)")
            let letter = scene.rimeRoot.appendingPathComponent("shared/luna_pinyin.schema.yaml")
            if FileManager.default.fileExists(atPath: letter.path) {
                let letterSHA = sha(try Data(contentsOf: letter))
                XCTAssertEqual(letterSHA, LunaT9SchemaCompatibility.sourceSHA256)
            }
            print("GATE6_UNAVAILABLE_MS point=\(point.rawValue) ms=\(unavailableMs)")
            LunaT9ProductionDeploymentSupport.debugInjection = nil
        }
    }

    func testUserdbSurvivesTwentySixAndNineKeyRoundTripWhenLearningOn() throws {
        XCTAssertNil(RimeT9SmokeProbe.selectAndConfirmHook)
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        _ = try RimeBuiltinResourceInstaller().install(
            sourceRoot: scene.source,
            rimeRoot: scene.rimeRoot,
            afterInstallingResources: {
                try LunaT9ProductionDeploymentSupport.commitInInstallerCallback(
                    defaults: scene.defaults, rimeRoot: scene.rimeRoot)
            }
        )
        try maintain(scene)
        let user = scene.rimeRoot.appendingPathComponent("user")
        let shared = scene.rimeRoot.appendingPathComponent("shared")
        func digest() -> [String: String] { userdbState(user) }
        let baseline = digest()
        try typeAndCommit(scene, schema: "luna_pinyin", keys: "nihao")
        let after26 = digest()
        XCTAssertNotEqual(after26, baseline, "learning on must change userdb from a fresh directory")
        let suite = scene.defaults
        suite.set("luna_pinyin", forKey: "rime_active_schema")
        suite.set("luna_pinyin_t9", forKey: KeyboardLayoutSettingsKey.schemeBinding9)
        suite.set(KeyboardLayoutStyle.nineKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        let fingerprint = NineKeyReadiness.fingerprint(schemaID: "luna_pinyin_t9", sharedDirectory: shared)
        let marker = RimeT9ReadinessMarker(
            ready: true, compatibilityVersion: "1", resourceFingerprint: fingerprint ?? "")
        if let data = try? JSONEncoder().encode(marker) {
            suite.set(data, forKey: "rime_luna_t9_readiness_marker")
        }
        let selection = RimeRuntimeSelectionBridge.resolve(
            defaults: suite, sharedDataDir: shared.path)
        XCTAssertEqual(selection.effectiveSchemaID, "luna_pinyin_t9")
        try typeAndCommit(scene, schema: "luna_pinyin_t9", keys: "6446")
        let after9 = digest()
        XCTAssertFalse(after9.isEmpty, "nine-key step left no readable userdb")
        XCTAssertNotEqual(after9, after26)
        suite.set(KeyboardLayoutStyle.twentySixKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        let back = RimeRuntimeSelectionBridge.resolve(defaults: suite, sharedDataDir: shared.path)
        XCTAssertEqual(back.effectiveSchemaID, "luna_pinyin")
        try typeAndCommit(scene, schema: "luna_pinyin", keys: "nihao")
        let afterBack = digest()
        XCTAssertFalse(afterBack.isEmpty, "return to 26-key left no readable userdb")
        XCTAssertNotEqual(afterBack, baseline)
    }

    func testUserdbDigestStaysPutWhenLearningOff() throws {
        let scene = try makeScene(learning: false)
        defer { try? FileManager.default.removeItem(at: scene.root) }
        _ = try RimeBuiltinResourceInstaller().install(
            sourceRoot: scene.source,
            rimeRoot: scene.rimeRoot,
            afterInstallingResources: {
                try LunaT9ProductionDeploymentSupport.commitInInstallerCallback(
                    defaults: scene.defaults, rimeRoot: scene.rimeRoot)
            }
        )
        try maintain(scene)
        let user = scene.rimeRoot.appendingPathComponent("user")
        let before = userdbState(user)
        try typeAndCommit(scene, schema: "luna_pinyin", keys: "nihao")
        XCTAssertEqual(userdbState(user), before)
    }

    /// Records every injected seam hit so a test can assert on the side effects
    /// the callback actually took instead of on its internal branching.
    private final class DebugHits {
        var points: [LunaT9DeploymentSupport.Point] = []

        func count(_ point: LunaT9DeploymentSupport.Point) -> Int {
            points.filter { $0 == point }.count
        }
    }

    private func derivedURL(_ scene: Scene) -> URL {
        scene.rimeRoot.appendingPathComponent("shared", isDirectory: true)
            .appendingPathComponent(LunaT9ProductionDeploymentSupport.derivedSchemaFileName)
    }

    private func derivedReceiptURL(_ scene: Scene) -> URL {
        scene.rimeRoot.appendingPathComponent(
            LunaT9ProductionDeploymentSupport.DerivedReceipt.fileName)
    }

    /// One installer run with the production callback installed.
    private func installCallback(_ scene: Scene, hits: DebugHits? = nil) throws {
        LunaT9ProductionDeploymentSupport.debugInjection = hits.map { recorder in
            { point in recorder.points.append(point) }
        }
        defer { LunaT9ProductionDeploymentSupport.debugInjection = nil }
        _ = try RimeBuiltinResourceInstaller().install(
            sourceRoot: scene.source,
            rimeRoot: scene.rimeRoot,
            afterInstallingResources: {
                try LunaT9ProductionDeploymentSupport.commitInInstallerCallback(
                    defaults: scene.defaults, rimeRoot: scene.rimeRoot)
            }
        )
    }

    /// Stand-in for a compiled nine-key artifact: the name is the one
    /// `clearDerivedBuildCaches` deletes, so survival means the cache was kept.
    private func seedDerivedCacheMarkers(_ scene: Scene) throws -> [URL] {
        var markers: [URL] = []
        for relative in ["shared/build", "user/build"] {
            let directory = scene.rimeRoot.appendingPathComponent(relative, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            let marker = directory.appendingPathComponent(
                LunaT9ProductionDeploymentSupport.derivedSchemaFileName)
            try Data("stale-compiled".utf8).write(to: marker)
            markers.append(marker)
        }
        return markers
    }

    private func assertStillPresent(_ markers: [URL], _ message: String) {
        for marker in markers {
            XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), message)
        }
    }

    private func assertRemoved(_ markers: [URL], _ message: String) {
        for marker in markers {
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), message)
        }
    }

    /// Precondition guard: proves the gate can match at all. Without it a gate
    /// that never matches would make every "clears the cache" test pass for the
    /// wrong reason.
    private func assertUnchangedStateSkips(_ scene: Scene) throws {
        let markers = try seedDerivedCacheMarkers(scene)
        let hits = DebugHits()
        try installCallback(scene, hits: hits)
        XCTAssertEqual(hits.count(.cacheDelete), 0, "precondition: the gate must prove a skip")
        XCTAssertEqual(hits.count(.sourceReplace), 0, "precondition: a proven skip must not rewrite")
        XCTAssertEqual(hits.count(.sourceWrite), 0, "precondition: a proven skip must not stage")
        XCTAssertGreaterThan(hits.count(.overlayReplace), 0, "precondition: sync must still run")
        assertStillPresent(markers, "precondition: a proven skip must keep the compiled cache")
    }

    func testUnchangedDerivedBytesSkipCacheClearButStillSyncOverlays() throws {
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        try installCallback(scene)
        XCTAssertEqual(
            sha(try Data(contentsOf: derivedURL(scene))),
            LunaT9SchemaCompatibility.outputSHA256)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: derivedReceiptURL(scene).path),
            "a successful callback must leave the derived receipt")
        XCTAssertNotNil(
            LunaT9ProductionDeploymentSupport.derivedSkipProof(rimeRoot: scene.rimeRoot),
            "unchanged bytes must satisfy the skip gate")
        let before = try Data(contentsOf: derivedURL(scene))
        let markers = try seedDerivedCacheMarkers(scene)
        let hits = DebugHits()
        try installCallback(scene, hits: hits)
        XCTAssertEqual(hits.count(.cacheDelete), 0, "unchanged bytes must keep the compiled cache")
        XCTAssertEqual(hits.count(.sourceReplace), 0, "unchanged bytes must not rewrite the schema")
        assertStillPresent(markers, "unchanged bytes must keep the compiled cache")
        XCTAssertGreaterThan(hits.count(.overlayReplace), 0, "syncCustomYamlFiles must still run")
        XCTAssertEqual(try Data(contentsOf: derivedURL(scene)), before)
    }

    func testTamperedDerivedFileClearsCacheAndRewrites() throws {
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        try installCallback(scene)
        try assertUnchangedStateSkips(scene)
        try Data("tampered-derived".utf8).write(to: derivedURL(scene))
        let markers = try seedDerivedCacheMarkers(scene)
        let hits = DebugHits()
        try installCallback(scene, hits: hits)
        XCTAssertGreaterThan(hits.count(.cacheDelete), 0)
        XCTAssertGreaterThan(hits.count(.sourceReplace), 0)
        assertRemoved(markers, "a tampered derived file must clear the compiled cache")
        XCTAssertEqual(
            sha(try Data(contentsOf: derivedURL(scene))),
            LunaT9SchemaCompatibility.outputSHA256)
    }

    func testEditedOverlayClearsDerivedCaches() throws {
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        try installCallback(scene)
        try assertUnchangedStateSkips(scene)
        let overlay = scene.rimeRoot.appendingPathComponent("user/default.custom.yaml")
        let edited = try String(contentsOf: overlay, encoding: .utf8) + "# hand edit\n"
        try edited.write(to: overlay, atomically: true, encoding: .utf8)
        let markers = try seedDerivedCacheMarkers(scene)
        let hits = DebugHits()
        try installCallback(scene, hits: hits)
        XCTAssertGreaterThan(hits.count(.cacheDelete), 0)
        XCTAssertGreaterThan(hits.count(.sourceReplace), 0)
        assertRemoved(markers, "an edited overlay must clear the compiled cache")
    }

    func testEditedDerivedOverlayClearsDerivedCaches() throws {
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        try installCallback(scene)
        try assertUnchangedStateSkips(scene)
        let overlay = scene.rimeRoot
            .appendingPathComponent("user", isDirectory: true)
            .appendingPathComponent(LunaT9ProductionDeploymentSupport.derivedOverlayFileName)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: overlay.path),
            "the derived overlay must exist after a successful callback")
        let edited = try String(contentsOf: overlay, encoding: .utf8) + "# hand edit\n"
        try edited.write(to: overlay, atomically: true, encoding: .utf8)
        let markers = try seedDerivedCacheMarkers(scene)
        let hits = DebugHits()
        try installCallback(scene, hits: hits)
        XCTAssertGreaterThan(hits.count(.cacheDelete), 0)
        assertRemoved(markers, "an edited nine-key overlay must clear the compiled cache")
    }

    func testEditedOverlayReceiptClearsDerivedCaches() throws {
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        try installCallback(scene)
        try assertUnchangedStateSkips(scene)
        let receipt = scene.rimeRoot.appendingPathComponent(
            RimeBuiltinResourceInstaller.overlayReceiptFileName)
        let original = try Data(contentsOf: receipt)
        try (original + Data("\n".utf8)).write(to: receipt)
        let markers = try seedDerivedCacheMarkers(scene)
        let hits = DebugHits()
        try installCallback(scene, hits: hits)
        XCTAssertGreaterThan(hits.count(.cacheDelete), 0)
        XCTAssertGreaterThan(hits.count(.sourceReplace), 0)
        assertRemoved(markers, "a changed overlay receipt must clear the compiled cache")
    }

    func testMissingReceiptFallsBackToFullPath() throws {
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        try installCallback(scene)
        try assertUnchangedStateSkips(scene)
        try FileManager.default.removeItem(at: derivedReceiptURL(scene))
        let markers = try seedDerivedCacheMarkers(scene)
        let hits = DebugHits()
        try installCallback(scene, hits: hits)
        XCTAssertGreaterThan(hits.count(.cacheDelete), 0)
        XCTAssertGreaterThan(hits.count(.sourceReplace), 0)
        assertRemoved(markers, "a missing receipt must take the full path")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: derivedReceiptURL(scene).path),
            "the full path must leave a fresh receipt")
    }

    func testUnreadableReceiptFallsBackToFullPath() throws {
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        try installCallback(scene)
        try assertUnchangedStateSkips(scene)
        try Data("not-a-receipt".utf8).write(to: derivedReceiptURL(scene))
        let markers = try seedDerivedCacheMarkers(scene)
        let hits = DebugHits()
        try installCallback(scene, hits: hits)
        XCTAssertGreaterThan(hits.count(.cacheDelete), 0)
        assertRemoved(markers, "an unreadable receipt must take the full path")
    }

    func testBaseSchemaChangeClearsDerivedCaches() throws {
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        try installCallback(scene)
        // The gate must be provably satisfiable before the drift, otherwise the
        // assertion below would pass because the gate never matched at all.
        try assertUnchangedStateSkips(scene)
        let base = scene.rimeRoot.appendingPathComponent("shared/luna_pinyin.schema.yaml")
        let drifted = try String(contentsOf: base, encoding: .utf8) + "# upstream drift\n"
        try drifted.write(to: base, atomically: true, encoding: .utf8)
        let markers = try seedDerivedCacheMarkers(scene)
        let hits = DebugHits()
        LunaT9ProductionDeploymentSupport.debugInjection = { point in hits.points.append(point) }
        defer { LunaT9ProductionDeploymentSupport.debugInjection = nil }
        // A drifted base can no longer produce the frozen derived bytes, so the
        // full path fails closed instead of skipping on the stale receipt.
        XCTAssertThrowsError(
            try LunaT9ProductionDeploymentSupport.commitInInstallerCallback(
                defaults: scene.defaults, rimeRoot: scene.rimeRoot)
        )
        XCTAssertGreaterThan(hits.count(.cacheDelete), 0)
        assertRemoved(markers, "a changed base schema must clear the compiled cache")
        XCTAssertEqual(
            sha(try Data(contentsOf: derivedURL(scene))),
            LunaT9SchemaCompatibility.outputSHA256,
            "the previous derived bytes must survive a failed rewrite")
    }

    func testSettingsEditInSameRunStillClearsDerivedCaches() throws {
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        try installCallback(scene)
        try assertUnchangedStateSkips(scene)
        scene.defaults.set(7, forKey: "rime_page_size")
        let markers = try seedDerivedCacheMarkers(scene)
        let hits = DebugHits()
        try installCallback(scene, hits: hits)
        XCTAssertGreaterThan(
            hits.count(.cacheDelete), 0,
            "overlay bytes moved by this run's sync must clear the compiled cache")
        assertRemoved(markers, "new overlay bytes must clear the compiled cache")
        let defaults = try String(
            contentsOf: scene.rimeRoot.appendingPathComponent("user/default.custom.yaml"),
            encoding: .utf8)
        XCTAssertTrue(defaults.contains("page_size"))
        let settledMarkers = try seedDerivedCacheMarkers(scene)
        let settled = DebugHits()
        try installCallback(scene, hits: settled)
        XCTAssertEqual(
            settled.count(.cacheDelete), 0,
            "the refreshed receipt must allow the next unchanged run to skip")
        assertStillPresent(settledMarkers, "the refreshed receipt must allow a skip")
    }

    func testSkippedDerivedDeploymentPassesT9Smoke() throws {
        XCTAssertNil(RimeT9SmokeProbe.selectAndConfirmHook)
        let scene = try makeScene()
        defer { try? FileManager.default.removeItem(at: scene.root) }
        try installCallback(scene)
        XCTAssertNotNil(
            LunaT9ProductionDeploymentSupport.derivedSkipProof(rimeRoot: scene.rimeRoot),
            "the second run must be allowed to skip")
        let hits = DebugHits()
        try installCallback(scene, hits: hits)
        XCTAssertEqual(hits.count(.sourceReplace), 0, "the second run must skip the rewrite")
        XCTAssertEqual(hits.count(.cacheDelete), 0, "the second run must skip the cache clear")
        try deployAndSmoke(scene)
    }

    private func deployAndSmoke(_ scene: Scene) throws {
        try maintain(scene)
        let shared = scene.rimeRoot.appendingPathComponent("shared").path
        let user = scene.rimeRoot.appendingPathComponent("user").path
        XCTAssertTrue(
            RimeT9SmokeProbe.verify(
                sharedDataDir: shared, userDataDir: user, schemaID: "luna_pinyin_t9", input: "6446"))
        let check = LunaT9ProductionDeploymentSupport.recheckCompiled(
            sharedDataURL: URL(fileURLWithPath: shared),
            userDataURL: URL(fileURLWithPath: user))
        XCTAssertFalse(check.failed, check.step.reason)
    }

    private func maintain(_ scene: Scene) throws {
        let manager = RimeSessionManager()
        let shared = scene.rimeRoot.appendingPathComponent("shared").path
        let user = scene.rimeRoot.appendingPathComponent("user").path
        XCTAssertTrue(manager.setup(withSharedDataDir: shared, userDataDir: user))
        XCTAssertTrue(manager.initializeEngine())
        defer { manager.finalize() }
        let api = try XCTUnwrap(rime_get_api())
        let start = try XCTUnwrap(api.pointee.start_maintenance)
        let join = try XCTUnwrap(api.pointee.join_maintenance_thread)
        XCTAssertNotEqual(start(1), 0)
        join()
    }

    private func typeAndCommit(_ scene: Scene, schema: String, keys: String) throws {
        let manager = RimeSessionManager()
        let shared = scene.rimeRoot.appendingPathComponent("shared").path
        let user = scene.rimeRoot.appendingPathComponent("user").path
        XCTAssertTrue(manager.setup(withSharedDataDir: shared, userDataDir: user))
        XCTAssertTrue(manager.initializeEngine())
        defer { manager.finalize() }
        XCTAssertTrue(manager.createSession())
        XCTAssertTrue(manager.selectSchema(schema))
        _ = manager.replaceInput(keys)
        let selected = manager.selectCandidate(atGlobalIndex: 0)
        let committed = manager.commitComposition()
        let text =
            (selected[RimeKeyCommit] as? String ?? "") + (committed[RimeKeyCommit] as? String ?? "")
        XCTAssertFalse(text.isEmpty, "schema \(schema) keys \(keys) produced no commit")
    }

    private func userdbState(_ user: URL) -> [String: String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: user, includingPropertiesForKeys: nil) else { return [:] }
        var state: [String: String] = [:]
        for entry in entries where entry.lastPathComponent.contains("userdb") {
            if (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                if let files = try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) {
                    for file in files {
                        if let data = try? Data(contentsOf: file) {
                            state["\(entry.lastPathComponent)/\(file.lastPathComponent)"] = sha(data)
                        }
                    }
                }
            } else if let data = try? Data(contentsOf: entry) {
                state[entry.lastPathComponent] = sha(data)
            }
        }
        return state
    }

    private struct Scene {
        let root: URL
        let source: URL
        let rimeRoot: URL
        let defaults: UserDefaults
    }

    private func makeScene(learning: Bool = true) throws -> Scene {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "luna-t9-prod-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("RimeBuiltin", isDirectory: true)
        let builtin = repository.appendingPathComponent("Universe Keyboard/RimeBuiltin")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let names =
            RimeBuiltinResourceInstaller.requiredRelativePaths + [
                RimeBuiltinResourceInstaller.manifestFileName
            ]
        for relative in names {
            let from = builtin.appendingPathComponent(relative)
            let to = source.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: from, to: to)
        }
        let rimeRoot = root.appendingPathComponent("Rime", isDirectory: true)
        try FileManager.default.createDirectory(
            at: rimeRoot.appendingPathComponent("user"), withIntermediateDirectories: true)
        let suite = "luna-t9-prod-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set("luna_pinyin", forKey: "rime_active_schema")
        defaults.set(learning, forKey: RimeUserDictionarySettings.lunaPinyinEnabledKey)
        return Scene(root: root, source: source, rimeRoot: rimeRoot, defaults: defaults)
    }

    private func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
