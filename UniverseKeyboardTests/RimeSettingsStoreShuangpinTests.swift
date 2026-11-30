import Foundation
import KeyboardCore
import RimeBridge
import XCTest

import struct os.OSAllocatedUnfairLock

@testable import KeyboardCore
@testable import Universe_Keyboard

/// PB-017 PR-3：双拼设置接线（26 键 picker 追加、共享目录物化、模糊音置灰门卫）。
@MainActor
final class RimeSettingsStoreShuangpinTests: XCTestCase {
    // MARK: - Fixtures（与 RimeSettingsStoreTests 同构，独立私有副本避免交叉耦合）

    private func makeStore(
        settings values: [String: Any] = [:],
        archiveInstaller: ShuangpinArchiveInstaller = ShuangpinArchiveInstaller(),
        blockFirstDeployment: Bool = false
    ) -> (store: RimeSettingsStore, deployment: ShuangpinDeploymentService) {
        let deployment = ShuangpinDeploymentService(succeeded: true, blockFirst: blockFirstDeployment)
        let store = RimeSettingsStore(
            schemaManager: SchemaManager(
                settings: ShuangpinSharedSettingsStore(values: values),
                sourceSelector: ShuangpinSourceSelector(),
                archiveDownloader: ShuangpinArchiveDownloader(),
                archiveInstaller: archiveInstaller,
                deploymentService: deployment
            ),
            persistence: ShuangpinStubPersistence(),
            userDictionaryBackupService: ShuangpinBackupService()
        )
        return (store, deployment)
    }

    // MARK: - 26 键 picker 追加内置双拼变体

    func testTwentySixKeyChoicesAppendBuiltinShuangpinVariants() throws {
        let (store, _) = makeStore()
        let choices = store.twentySixKeySchemeChoices
        let ids = choices.map(\.schemaID)

        XCTAssertTrue(ids.contains("double_pinyin_flypy"), String(describing: ids))
        XCTAssertTrue(ids.contains("double_pinyin"), String(describing: ids))

        let flypy = try XCTUnwrap(choices.first { $0.schemaID == "double_pinyin_flypy" })
        XCTAssertEqual(flypy.name, "小鹤双拼")
        XCTAssertEqual(flypy.source, .builtin)
        XCTAssertTrue(flypy.installed)
        XCTAssertFalse(flypy.isDownloadable)
        XCTAssertNil(flypy.licenseDescriptor)

        let zrm = try XCTUnwrap(choices.first { $0.schemaID == "double_pinyin" })
        XCTAssertEqual(zrm.name, "自然码双拼")
        XCTAssertTrue(zrm.installed)

        // 既有全拼可选方案不被挤掉。
        XCTAssertTrue(ids.contains("luna_pinyin"), String(describing: ids))
    }

    func testShuangpinChoicesStayStableAcrossRefresh() {
        let (store, _) = makeStore()
        store.load()
        let first = store.twentySixKeySchemeChoices.filter {
            RimeShuangpinVariant.isDoublePinyinSchemaID($0.schemaID)
        }
        XCTAssertEqual(first.count, 2)
    }

    // MARK: - 切换双拼物化 schema 文件到共享目录

    func testSetSchemeBinding26MaterializesFlypySchemaWithLunaHost() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-shuangpin-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = ShuangpinArchiveInstaller(runtimeRoot: dir)
        let (store, deployment) = makeStore(archiveInstaller: installer)

        await store.setSchemeBinding26("double_pinyin_flypy")

        let yamlURL = dir.appendingPathComponent("double_pinyin_flypy.schema.yaml")
        XCTAssertTrue(FileManager.default.fileExists(atPath: yamlURL.path))
        let yaml = try String(contentsOf: yamlURL, encoding: .utf8)
        XCTAssertTrue(yaml.contains("schema_id: double_pinyin_flypy"))
        // 拍板 4：默认宿主为朙月（激活宿主非内置双拼宿主时兜底）。
        XCTAssertTrue(yaml.contains("dictionary: luna_pinyin"))

        // 既有绑定 / 激活别名 / 部署通知链保持既有语义。
        XCTAssertEqual(installer.sharedDataDirectoryURL(), dir)
        let requestCount = await deployment.requests.count
        XCTAssertEqual(requestCount, 1)
    }

    func testSetSchemeBinding26MaterializesZrmSchemaFollowingIceHost() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-shuangpin-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = ShuangpinArchiveInstaller(runtimeRoot: dir)
        try makeRimeIceShuangpinInventory(at: dir)
        let (store, _) = makeStore(
            settings: ["rime_active_schema": "rime_ice"],
            archiveInstaller: installer
        )
        store.load()
        XCTAssertEqual(store.activeSchemaID, "rime_ice")

        await store.setSchemeBinding26("double_pinyin")

        let yaml = try String(
            contentsOf: dir.appendingPathComponent("double_pinyin.schema.yaml"), encoding: .utf8)
        XCTAssertTrue(yaml.contains("schema_id: double_pinyin"))
        // 拍板 4：跟随当前激活宿主词库（雾凇）。
        XCTAssertTrue(yaml.contains("dictionary: rime_ice"))
    }

    func testSetSchemeBinding26WritesProvenanceBindingAndActiveSchemaInOrder() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-shuangpin-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (store, deployment) = makeStore(archiveInstaller: ShuangpinArchiveInstaller(runtimeRoot: dir))
        let manager =
            Mirror(reflecting: store).children.first {
                $0.label == "schemaManager"
            }?.value as? SchemaManager
        let settings = try XCTUnwrap(manager?.settings as? ShuangpinSharedSettingsStore)

        await store.setSchemeBinding26("double_pinyin_flypy")

        XCTAssertEqual(
            settings.writeLog.prefix(4),
            [
                "rime_shuangpin_host_provenance_flypy",
                KeyboardLayoutSettingsKey.schemeBinding26,
                "rime_active_schema",
                "synchronize",
            ]
        )
        let deploymentRequests = await deployment.requests
        XCTAssertEqual(deploymentRequests.count, 1)
    }

    func testFailedMaterializationKeepsPriorRouteAndNeverDeploys() async throws {
        let unwritableRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-shuangpin-unwritable-\(UUID().uuidString)", isDirectory: false)
        try Data().write(to: unwritableRoot)
        defer { try? FileManager.default.removeItem(at: unwritableRoot) }
        let (store, deployment) = makeStore(
            settings: [
                KeyboardLayoutSettingsKey.schemeBinding26: "rime_ice",
                "rime_active_schema": "rime_ice",
                "rime_shuangpin_host_provenance_flypy": "luna_pinyin",
            ],
            archiveInstaller: ShuangpinArchiveInstaller(runtimeRoot: unwritableRoot)
        )
        let manager =
            Mirror(reflecting: store).children.first {
                $0.label == "schemaManager"
            }?.value as? SchemaManager
        let settings = try XCTUnwrap(manager?.settings as? ShuangpinSharedSettingsStore)

        await store.setSchemeBinding26("double_pinyin_flypy")

        XCTAssertEqual(settings.string(forKey: KeyboardLayoutSettingsKey.schemeBinding26), "rime_ice")
        XCTAssertEqual(settings.string(forKey: "rime_active_schema"), "rime_ice")
        XCTAssertNil(settings.string(forKey: "rime_shuangpin_host_provenance_flypy"))
        let deploymentRequests = await deployment.requests
        XCTAssertEqual(deploymentRequests.count, 0)
    }

    // MARK: - S1-3 materialize diagnostic lines (PB-LOG-D3-BLINDSPOT-IMPL-001)

    /// 物化成功路径：成功写入 + 偏好提交之后恰好一条 `result=ok` 行（[INFO] [CONFIG]）。
    func testMaterializeSuccessEmitsSingleOkLine() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-shuangpin-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = ShuangpinArchiveInstaller(runtimeRoot: dir)
        let (store, _) = makeStore(archiveInstaller: installer)

        try await withCapturedLogger { capture in
            await store.setSchemeBinding26("double_pinyin_flypy")

            let lines = await capture.snapshotForTesting().persistedLines
            let oks = lines.filter {
                $0.hasSuffix("SCHEMA materialize id=double_pinyin_flypy hostBase=luna_pinyin result=ok")
            }
            XCTAssertEqual(oks.count, 1, String(describing: lines))
            XCTAssertTrue(oks[0].contains("[INFO] [CONFIG] "), oks[0])
        }
    }

    /// 物化失败路径（复用 unwritableRoot 注入）：catch 分支恰好一条 `result=fail reason=…`
    /// 行（[WARN] [CONFIG]）；既有回滚语义（先路由保持、零部署）不变。
    func testMaterializeFailureEmitsSingleFailLineAndKeepsPriorRoute() async throws {
        let unwritableRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-shuangpin-unwritable-\(UUID().uuidString)", isDirectory: false)
        try Data().write(to: unwritableRoot)
        defer { try? FileManager.default.removeItem(at: unwritableRoot) }
        let (store, deployment) = makeStore(
            settings: [
                KeyboardLayoutSettingsKey.schemeBinding26: "rime_ice",
                "rime_active_schema": "rime_ice",
                "rime_shuangpin_host_provenance_flypy": "luna_pinyin",
            ],
            archiveInstaller: ShuangpinArchiveInstaller(runtimeRoot: unwritableRoot)
        )
        let manager =
            Mirror(reflecting: store).children.first {
                $0.label == "schemaManager"
            }?.value as? SchemaManager
        let settings = try XCTUnwrap(manager?.settings as? ShuangpinSharedSettingsStore)

        try await withCapturedLogger { capture in
            await store.setSchemeBinding26("double_pinyin_flypy")

            let lines = await capture.snapshotForTesting().persistedLines
            let fails = lines.filter {
                $0.contains(
                    "SCHEMA materialize id=double_pinyin_flypy hostBase=luna_pinyin result=fail reason="
                )
            }
            XCTAssertEqual(fails.count, 1, String(describing: lines))
            XCTAssertTrue(fails[0].contains("[WARN] [CONFIG] "), fails[0])
            XCTAssertEqual(settings.string(forKey: KeyboardLayoutSettingsKey.schemeBinding26), "rime_ice")
            XCTAssertEqual(settings.string(forKey: "rime_active_schema"), "rime_ice")
            let requests = await deployment.requests
            XCTAssertEqual(requests.count, 0)
        }
    }

    func testSetSchemeBinding26ForFullPinyinDoesNotWriteShuangpinFiles() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-shuangpin-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = ShuangpinArchiveInstaller(runtimeRoot: dir)
        let (store, _) = makeStore(archiveInstaller: installer)

        await store.setSchemeBinding26("luna_pinyin")

        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("double_pinyin_flypy.schema.yaml").path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("double_pinyin.schema.yaml").path))
    }

    /// Matches the production resource contract checked by
    /// `rimeIceShuangpinInventoryIsComplete` without coupling this fixture to
    /// the real shared container.
    private func makeRimeIceShuangpinInventory(at root: URL) throws {
        let files = [
            "rime_ice.schema.yaml", "rime_ice.dict.yaml", "melt_eng.schema.yaml",
            "melt_eng.dict.yaml", "custom_phrase.txt", "rime_ice_preset.yaml",
        ]
        try files.forEach { try Data().write(to: root.appendingPathComponent($0)) }
        try ["cn_dicts", "en_dicts"].forEach {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent($0), withIntermediateDirectories: true)
        }
    }

    // MARK: - 模糊音置灰门卫（26 键双拼激活态）

    func testShuangpinBindingGreysManagedFuzzyPinyin() {
        let values: [String: Any] = [
            KeyboardLayoutSettingsKey.layoutStyle: KeyboardLayoutStyle.twentySixKey.rawValue,
            KeyboardLayoutSettingsKey.schemeBinding26: "double_pinyin_flypy",
        ]
        let (store, _) = makeStore(settings: values)

        XCTAssertEqual(store.settingsCapabilitySchemaID, "double_pinyin_flypy")
        XCTAssertFalse(store.supportsManagedFuzzyPinyin)
        // 提示文案用产品名，不落裸 schema ID。
        XCTAssertEqual(store.settingsCapabilitySchemeDisplayName, "小鹤双拼")
        XCTAssertTrue(store.fuzzyPinyinCapabilityStatusText.contains("小鹤双拼"))
    }

    func testNaturalCodeBindingReportsProductDisplayName() {
        let values: [String: Any] = [
            KeyboardLayoutSettingsKey.layoutStyle: KeyboardLayoutStyle.twentySixKey.rawValue,
            KeyboardLayoutSettingsKey.schemeBinding26: "double_pinyin",
        ]
        let (store, _) = makeStore(settings: values)

        XCTAssertFalse(store.supportsManagedFuzzyPinyin)
        XCTAssertEqual(store.settingsCapabilitySchemeDisplayName, "自然码双拼")
    }

    func testFullPinyinBindingKeepsManagedFuzzyPinyinAvailable() {
        let values: [String: Any] = [
            KeyboardLayoutSettingsKey.layoutStyle: KeyboardLayoutStyle.twentySixKey.rawValue,
            KeyboardLayoutSettingsKey.schemeBinding26: "rime_ice",
        ]
        let (store, _) = makeStore(settings: values)

        XCTAssertTrue(store.supportsManagedFuzzyPinyin)
    }

    // MARK: - 九宫格切换退出双拼门卫

    // MARK: - G-A2（REL-105-D3A）：部署在飞时切换 → 持久化意图 + 自愈

    private func managerSettings(for store: RimeSettingsStore) throws -> ShuangpinSharedSettingsStore {
        let manager =
            Mirror(reflecting: store).children.first {
                $0.label == "schemaManager"
            }?.value as? SchemaManager
        return try XCTUnwrap(manager?.settings as? ShuangpinSharedSettingsStore)
    }

    /// 切换瞬间已有部署在飞：物化照常完成、部署静默跳过时必须落持久化意图，
    /// 下一次 triggerPendingDeploymentIfNeeded（设置页出现 / 启动）自愈补部署。
    func testSwitchDuringDeploymentPersistsPendingIntentAndSelfHeals() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-shuangpin-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = ShuangpinArchiveInstaller(runtimeRoot: dir)
        let (store, deployment) = makeStore(archiveInstaller: installer)
        let settings = try managerSettings(for: store)

        store.deploymentState = .deploying
        await store.setSchemeBinding26("double_pinyin_flypy")

        // 物化照常完成；绑定写入成功；部署因在飞被跳过（零部署请求）。
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("double_pinyin_flypy.schema.yaml").path
            )
        )
        XCTAssertEqual(
            settings.string(forKey: KeyboardLayoutSettingsKey.schemeBinding26),
            "double_pinyin_flypy"
        )
        let skippedRequests = await deployment.requests
        XCTAssertEqual(skippedRequests.count, 0)

        // 跳过不得静默丢弃意图：pendingDeployKey 必须持久化。
        XCTAssertEqual(settings.bool(forKey: RimeShuangpinDeploymentIntent.pendingDeployKey), true)
        XCTAssertEqual(settings.bool(forKey: "rime_needs_deploy"), true)

        // 自愈：部署结束后下次 triggerPendingDeploymentIfNeeded 补上部署。
        store.deploymentState = .idle
        await store.triggerPendingDeploymentIfNeeded()
        let healedRequests = await deployment.requests
        XCTAssertEqual(healedRequests.count, 1, "pending switch intent must self-heal a deployment")
    }

    /// A switch armed while a real deployment is running must survive that
    /// deployment's success cleanup. This exercises the actual completion path
    /// instead of manually resetting the UI state.
    func testSwitchArmedDuringRealDeploymentSurvivesSuccessAndSelfHeals() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-shuangpin-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = ShuangpinArchiveInstaller(runtimeRoot: dir)
        let (store, deployment) = makeStore(archiveInstaller: installer, blockFirstDeployment: true)
        let settings = try managerSettings(for: store)

        let oldDeployment = Task { await store.triggerDeployment() }
        await deployment.waitUntilFirstRequest()
        await store.setSchemeBinding26("double_pinyin_flypy")
        XCTAssertEqual(
            settings.bool(forKey: RimeShuangpinDeploymentIntent.pendingDeployKey),
            true,
            "a switch skipped during deployment must persist its intent"
        )
        XCTAssertEqual(settings.bool(forKey: "rime_needs_deploy"), true)

        await deployment.finishFirstRequest()
        await oldDeployment.value
        let finalRequests = await deployment.requests
        XCTAssertEqual(finalRequests.count, 1)

        XCTAssertEqual(
            settings.bool(forKey: RimeShuangpinDeploymentIntent.pendingDeployKey),
            true,
            "older deployment success must not consume a newer switch intent"
        )
        XCTAssertEqual(settings.bool(forKey: "rime_needs_deploy"), true)

        await store.triggerPendingDeploymentIfNeeded()
        let healedRequests = await deployment.requests
        XCTAssertEqual(
            healedRequests.count,
            2,
            "retained newer switch intent must auto-trigger its own deployment"
        )
        XCTAssertEqual(settings.bool(forKey: RimeShuangpinDeploymentIntent.pendingDeployKey), false)
        XCTAssertEqual(settings.bool(forKey: "rime_needs_deploy"), false)
    }

    // MARK: - G-A1/G-A2（REL-105-D3A）：锚点 DiagnosticEvent 进 journal 管道

    private final class AnchorCapture: Sendable {
        let lock = OSAllocatedUnfairLock<[RimeSchemaSwitchAnchorEvent]>(initialState: [])

        func append(_ event: RimeSchemaSwitchAnchorEvent) {
            lock.withLock { $0.append(event) }
        }

        var events: [RimeSchemaSwitchAnchorEvent] {
            lock.withLock { $0 }
        }
    }

    /// 与 RimeSchemaSwitchAnchorSink.Handler 对齐的值快照，便于断言。
    private struct RimeSchemaSwitchAnchorEvent: Equatable {
        let stage: DiagnosticEvent.SchemaSwitchStage
        let outcome: DiagnosticEvent.SchemaSwitchOutcome
        let requestedSchema: DiagnosticEvent.SchemaSwitchSchema?
        let realizedSchema: DiagnosticEvent.SchemaSwitchSchema?
        let hostSchema: DiagnosticEvent.SchemaSwitchSchema?
        let skipReason: DiagnosticEvent.SchemaSwitchSkipReason?
        let level: Logger.Level
    }

    private func withCapturedAnchors<T: Sendable>(
        _ body: (AnchorCapture) async throws -> T
    ) async rethrows -> T {
        let capture = AnchorCapture()
        let previous = RimeSchemaSwitchAnchorSink.shared.install { payload, level in
            guard case .anchor(let anchor) = payload else { return }
            capture.append(
                RimeSchemaSwitchAnchorEvent(
                    stage: anchor.stage,
                    outcome: anchor.outcome,
                    requestedSchema: anchor.requestedSchema,
                    realizedSchema: anchor.realizedSchema,
                    hostSchema: anchor.hostSchema,
                    skipReason: anchor.skipReason,
                    level: level
                )
            )
        }
        defer { RimeSchemaSwitchAnchorSink.shared.install(previous) }
        return try await body(capture)
    }

    /// 正常切换：materialize 成功锚点 + deployment started 锚点（同 operation 链）。
    func testSetSchemeBinding26EmitsMaterializeAndTriggerAnchors() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-shuangpin-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (store, _) = makeStore(archiveInstaller: ShuangpinArchiveInstaller(runtimeRoot: dir))

        await withCapturedAnchors { capture in
            await store.setSchemeBinding26("double_pinyin_flypy")

            let materialize = capture.events.filter { $0.stage == .materialize }
            XCTAssertEqual(materialize.count, 1, String(describing: capture.events))
            XCTAssertEqual(materialize[0].outcome, .succeeded)
            XCTAssertEqual(materialize[0].requestedSchema, .doublePinyinFlypy)
            XCTAssertEqual(materialize[0].hostSchema, .lunaPinyin)
            XCTAssertEqual(materialize[0].level, .info)

            let trigger = capture.events.filter { $0.stage == .deploymentTrigger }
            XCTAssertEqual(trigger.count, 1, String(describing: capture.events))
            XCTAssertEqual(trigger[0].outcome, .started)
            XCTAssertEqual(trigger[0].level, .info)
        }
    }

    /// 部署在飞时切换：materialize succeeded + deployment skipped(deployment_in_flight, WARN)。
    func testSetSchemeBinding26EmitsSkipAnchorWhenDeploymentInFlight() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-shuangpin-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (store, _) = makeStore(archiveInstaller: ShuangpinArchiveInstaller(runtimeRoot: dir))

        await withCapturedAnchors { capture in
            store.deploymentState = .deploying
            await store.setSchemeBinding26("double_pinyin_flypy")

            let materialize = capture.events.filter { $0.stage == .materialize }
            XCTAssertEqual(materialize.count, 1)
            XCTAssertEqual(materialize[0].outcome, .succeeded)

            let trigger = capture.events.filter { $0.stage == .deploymentTrigger }
            XCTAssertEqual(trigger.count, 1, String(describing: capture.events))
            XCTAssertEqual(trigger[0].outcome, .skipped)
            XCTAssertEqual(trigger[0].skipReason, .deploymentInFlight)
            XCTAssertEqual(trigger[0].level, .warning)
        }
    }

    func testNineKeySwitchExitsShuangpinFuzzyGate() {
        let values: [String: Any] = [
            KeyboardLayoutSettingsKey.layoutStyle: KeyboardLayoutStyle.nineKey.rawValue,
            KeyboardLayoutSettingsKey.schemeBinding26: "double_pinyin_flypy",
            KeyboardLayoutSettingsKey.schemeBinding9: "t9",
        ]
        let (store, _) = makeStore(settings: values)

        XCTAssertEqual(store.settingsCapabilitySchemaID, "rime_ice")
        XCTAssertTrue(store.supportsManagedFuzzyPinyin)
    }
}

// MARK: - Fixtures

@MainActor
private final class ShuangpinStubPersistence: RimeSettingsPersisting {
    private var values: [String: Any] = [:]

    func string(forKey key: String) -> String? { values[key] as? String }
    func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func hasValue(forKey key: String) -> Bool { values[key] != nil }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func synchronize() {}
}

@MainActor
private final class ShuangpinBackupService: RimeUserDictionaryBackingUp {
    func status(for schemaID: String) -> RimeUserDictionaryBackupStatus {
        RimeUserDictionaryBackupStatus(hasLearningData: false, latestBackupDate: nil, readiness: .noLearningData)
    }
    func backup(schemaID: String, displayName: String) -> RimeUserDictionaryOperationResult {
        RimeUserDictionaryOperationResult(succeeded: false, message: "")
    }
    func restoreLatest(schemaID: String, displayName: String) -> RimeUserDictionaryOperationResult {
        RimeUserDictionaryOperationResult(succeeded: false, message: "")
    }
    func resetLearningData(schemaID: String, displayName: String) -> RimeUserDictionaryOperationResult {
        RimeUserDictionaryOperationResult(succeeded: false, message: "")
    }
}

@MainActor
private final class ShuangpinSharedSettingsStore: SharedSettingsStoring, RimeSettingsPersisting {
    private var values: [String: Any]
    private(set) var writeLog: [String] = []

    init(values: [String: Any] = [:]) {
        self.values = values
    }

    func string(forKey key: String) -> String? { values[key] as? String }
    func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func hasValue(forKey key: String) -> Bool { values[key] != nil }
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) {
        writeLog.append(key)
        values[key] = value
    }
    func removeObject(forKey key: String) { values.removeValue(forKey: key) }
    func synchronize() { writeLog.append("synchronize") }
}

nonisolated private struct ShuangpinSourceSelector: SchemaSourceSelecting {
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

private struct ShuangpinArchiveDownloader: SchemaArchiveDownloading {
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

@MainActor
private final class ShuangpinArchiveInstaller: SchemaArchiveInstalling {
    private let runtimeRoot: URL?

    init(runtimeRoot: URL? = nil) {
        self.runtimeRoot = runtimeRoot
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
    { nil }
    func restoreUpgradeCheckpoint(_ checkpoint: SchemaUpgradeCheckpoint) throws {}
    func commitUpgradeCheckpoint(_ checkpoint: SchemaUpgradeCheckpoint) {}
    func stageSchemaUninstall(plan: RimeSchemeInstallationPlan) throws -> SchemaUninstallStaging {
        SchemaUninstallStaging(rootURL: URL(fileURLWithPath: "/tmp/staging"), movedRelativePaths: [])
    }
    func commitSchemaUninstall(_ staging: SchemaUninstallStaging, plan: RimeSchemeInstallationPlan) {}
    func rollbackSchemaUninstall(_ staging: SchemaUninstallStaging) {}
    func clearBuildCache(plan: RimeSchemeInstallationPlan) {}
    func sharedDataDirectoryURL() -> URL? {
        runtimeRoot ?? URL(fileURLWithPath: "/tmp/shared")
    }
    func runtimeDirectories() throws -> SchemaDeploymentDirectories {
        SchemaDeploymentDirectories(
            sharedDataURL: runtimeRoot ?? URL(fileURLWithPath: "/tmp/shared"),
            userDataURL: (runtimeRoot ?? URL(fileURLWithPath: "/tmp")).appendingPathComponent("user")
        )
    }
    func deploymentDirectories(pendingSchemaID: String?) throws -> SchemaDeploymentDirectories {
        SchemaDeploymentDirectories(
            sharedDataURL: runtimeRoot ?? URL(fileURLWithPath: "/tmp/shared"),
            userDataURL: (runtimeRoot ?? URL(fileURLWithPath: "/tmp")).appendingPathComponent("user")
        )
    }
}

// MARK: - Frozen seam harness (PB-LOG-D3-BLINDSPOT-IMPL-001)

/// In-memory capture logger installed via the frozen test seam. Its persistence
/// closures never touch the App Group `rime_diag_log` store.
private func makeCaptureLogger() -> Logger {
    let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
    return Logger(
        configuration: LoggerWriterConfiguration(
            persistence: LoggerPersistence(
                isCategoryEnabled: { _ in true },
                readLines: { lines.withLock { $0 } },
                persist: { updated, _ in lines.withLock { $0 = updated } },
                clear: { lines.withLock { $0 = [] } }
            )
        )
    )
}

/// Swaps `Logger.shared` for a capture logger for the duration of `body`.
/// Suites using the seam run serialized against the shared instance.
/// `@MainActor`：本文件用例均在主 actor 上驱动 store，闭包沿用其隔离域。
@MainActor
private func withCapturedLogger<T>(
    _ body: (Logger) async throws -> T
) async throws -> T {
    let capture = makeCaptureLogger()
    let original = Logger.shared
    Logger.replaceSharedForTesting(capture)
    defer { Logger.replaceSharedForTesting(original) }
    return try await body(capture)
}

private actor ShuangpinDeploymentService: RimeDeploymentServicing {
    let succeeded: Bool
    private(set) var requests: [RimeDeploymentRequest] = []
    private let blockFirst: Bool
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var finishWaiter: CheckedContinuation<Void, Never>?

    init(succeeded: Bool, blockFirst: Bool = false) {
        self.succeeded = succeeded
        self.blockFirst = blockFirst
    }

    func deploy(_ request: RimeDeploymentRequest) async throws -> RimeDeploymentResult {
        requests.append(request)
        if blockFirst && requests.count == 1 {
            startedWaiter?.resume()
            startedWaiter = nil
            await withCheckedContinuation { finishWaiter = $0 }
        }
        return RimeDeploymentResult(
            succeeded: succeeded,
            diagnosticMessage: "test",
            librimeVersion: succeeded ? "test-librime" : nil,
            runtimeSmokePassed: succeeded ? true : nil
        )
    }

    func waitUntilFirstRequest() async {
        if !requests.isEmpty { return }
        await withCheckedContinuation { startedWaiter = $0 }
    }

    func finishFirstRequest() {
        finishWaiter?.resume()
        finishWaiter = nil
    }
}
