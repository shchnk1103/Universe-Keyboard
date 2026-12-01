import Foundation
import XCTest

import struct os.OSAllocatedUnfairLock

@testable import KeyboardCore
@testable import RimeBridge

/// PB-017-SHUANGPIN-INPUT-FIX-001：双拼 schema 的部署注册（FIX-1）
/// 与启动回退候选（FIX-2）的行为门。
final class ShuangpinSchemaRegistrationTests: XCTestCase {
    // MARK: - Fixtures

    private func makeSyncFixture(
        binding26: String?,
        materializeVariant: RimeShuangpinVariant? = nil
    ) throws -> (rimeRoot: URL, defaults: UserDefaults, suite: String) {
        let runtime = try RimeBuiltinResourceInstallerTests.makeInstalledRuntimeFixture()
        if let materializeVariant {
            _ = try RimeConfigTemplates.materializeShuangpinSchema(
                variant: materializeVariant,
                baseSchemaID: "luna_pinyin",
                into: runtime.rimeRoot.appendingPathComponent("shared", isDirectory: true)
            )
        }
        let suite = "uk.shuangpin-reg.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set("luna_pinyin", forKey: "rime_active_schema")
        if let binding26 {
            defaults.set(binding26, forKey: KeyboardLayoutSettingsKey.schemeBinding26)
        }
        return (runtime.rimeRoot, defaults, suite)
    }

    private func readDefaultCustomYaml(rimeRoot: URL) throws -> String {
        try String(
            contentsOf:
                rimeRoot
                .appendingPathComponent("user", isDirectory: true)
                .appendingPathComponent("default.custom.yaml"),
            encoding: .utf8
        )
    }

    // MARK: - FIX-1 (a)：绑定 + 已物化 schema → schema_list 注册

    func testSyncRegistersMaterializedShuangpinBindingInSchemaList() throws {
        let (rimeRoot, defaults, suite) = try makeSyncFixture(
            binding26: "double_pinyin_flypy",
            materializeVariant: .flypy
        )
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: rimeRoot.deletingLastPathComponent())
        }

        XCTAssertTrue(
            RimeConfigManager.syncCustomYamlFiles(defaults: defaults, rimeRoot: rimeRoot)
        )
        let yaml = try readDefaultCustomYaml(rimeRoot: rimeRoot)
        XCTAssertTrue(yaml.contains("- schema: double_pinyin_flypy"), yaml)
        // 宿主全拼 schema 仍在列表中，回退路径可用。
        XCTAssertTrue(yaml.contains("- schema: luna_pinyin"), yaml)
    }

    // MARK: - FIX-1 (b)：物化文件缺失 → fail-closed 排除

    func testSyncExcludesShuangpinBindingWhenMaterializedFileMissing() throws {
        let (rimeRoot, defaults, suite) = try makeSyncFixture(
            binding26: "double_pinyin_flypy",
            materializeVariant: nil
        )
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: rimeRoot.deletingLastPathComponent())
        }

        XCTAssertTrue(
            RimeConfigManager.syncCustomYamlFiles(defaults: defaults, rimeRoot: rimeRoot)
        )
        let yaml = try readDefaultCustomYaml(rimeRoot: rimeRoot)
        XCTAssertFalse(yaml.contains("double_pinyin_flypy"), yaml)
        XCTAssertTrue(yaml.contains("- schema: luna_pinyin"), yaml)
    }

    func testSyncRegistersNaturalCodeBindingWhenMaterialized() throws {
        let (rimeRoot, defaults, suite) = try makeSyncFixture(
            binding26: "double_pinyin",
            materializeVariant: .zrm
        )
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: rimeRoot.deletingLastPathComponent())
        }

        XCTAssertTrue(
            RimeConfigManager.syncCustomYamlFiles(defaults: defaults, rimeRoot: rimeRoot)
        )
        let yaml = try readDefaultCustomYaml(rimeRoot: rimeRoot)
        XCTAssertTrue(yaml.contains("- schema: double_pinyin"), yaml)
    }

    // MARK: - S1-3 diagnostic lines (PB-LOG-D3-BLINDSPOT-IMPL-001)

    func testSyncLogsSchemaListAppendForMaterializedShuangpinBinding() async throws {
        let (rimeRoot, defaults, suite) = try makeSyncFixture(
            binding26: "double_pinyin_flypy",
            materializeVariant: .flypy
        )
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: rimeRoot.deletingLastPathComponent())
        }

        try await withCapturedLogger { capture in
            XCTAssertTrue(
                RimeConfigManager.syncCustomYamlFiles(defaults: defaults, rimeRoot: rimeRoot)
            )
            let lines = await capture.snapshotForTesting().persistedLines
            let appends = lines.filter {
                $0.hasSuffix("SCHEMA schema_list_append id=double_pinyin_flypy origin=materialized")
            }
            XCTAssertEqual(appends.count, 1, String(describing: lines))
            XCTAssertTrue(appends[0].contains("[INFO] [CONFIG] "), appends[0])
        }
    }

    func testSyncLogsSchemaListAppendWithPendingOriginForPendingSwitch() async throws {
        let (rimeRoot, defaults, suite) = try makeSyncFixture(
            binding26: "double_pinyin_flypy",
            materializeVariant: nil
        )
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: rimeRoot.deletingLastPathComponent())
        }

        try await withCapturedLogger { capture in
            XCTAssertTrue(
                RimeConfigManager.syncCustomYamlFiles(
                    defaults: defaults, rimeRoot: rimeRoot, pendingSchemaID: "double_pinyin_flypy"
                )
            )
            let lines = await capture.snapshotForTesting().persistedLines
            let appends = lines.filter {
                $0.hasSuffix("SCHEMA schema_list_append id=double_pinyin_flypy origin=pending")
            }
            XCTAssertEqual(appends.count, 1, String(describing: lines))
        }
    }

    func testSyncLogsSchemaListSkipWhenMaterializedFileMissing() async throws {
        let (rimeRoot, defaults, suite) = try makeSyncFixture(
            binding26: "double_pinyin_flypy",
            materializeVariant: nil
        )
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: rimeRoot.deletingLastPathComponent())
        }

        try await withCapturedLogger { capture in
            XCTAssertTrue(
                RimeConfigManager.syncCustomYamlFiles(defaults: defaults, rimeRoot: rimeRoot)
            )
            let lines = await capture.snapshotForTesting().persistedLines
            let skips = lines.filter {
                $0.hasSuffix("SCHEMA schema_list_skip id=double_pinyin_flypy reason=no_materialized_file")
            }
            XCTAssertEqual(skips.count, 1, String(describing: lines))
            XCTAssertTrue(skips[0].contains("[WARN] [CONFIG] "), skips[0])
            // The binding stays out of schema_list (fail-closed unchanged).
            XCTAssertFalse(lines.contains { $0.contains("schema_list_append id=double_pinyin_flypy") })
        }
    }

    func testSyncLogsSchemaListSkipWithPendingMismatchForConflictingPendingSwitch() async throws {
        let (rimeRoot, defaults, suite) = try makeSyncFixture(
            binding26: "double_pinyin_flypy",
            materializeVariant: nil
        )
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: rimeRoot.deletingLastPathComponent())
        }

        try await withCapturedLogger { capture in
            XCTAssertTrue(
                RimeConfigManager.syncCustomYamlFiles(
                    defaults: defaults, rimeRoot: rimeRoot, pendingSchemaID: "double_pinyin"
                )
            )
            let lines = await capture.snapshotForTesting().persistedLines
            let skips = lines.filter {
                $0.hasSuffix("SCHEMA schema_list_skip id=double_pinyin_flypy reason=pending_mismatch")
            }
            XCTAssertEqual(skips.count, 1, String(describing: lines))
        }
    }

    // MARK: - FIX-2 (c)：启动回退候选解析到 base schema

    func testStartupFallbackForShuangpinBindingResolvesToBaseSchema() {
        XCTAssertEqual(
            RimeStartupSchemaSelector.fallbackSchemaID(
                baseSchemaID: "luna_pinyin",
                schemeBinding26: "double_pinyin_flypy",
                effectiveSchemaID: "double_pinyin_flypy",
                hostProvenance: .lunaPinyin
            ),
            "luna_pinyin"
        )
        XCTAssertEqual(
            RimeStartupSchemaSelector.fallbackSchemaID(
                baseSchemaID: "rime_ice",
                schemeBinding26: "double_pinyin",
                effectiveSchemaID: "double_pinyin",
                hostProvenance: .rimeIce
            ),
            "rime_ice"
        )
    }

    func testProvenanceOverridesBindingDerivedBaseForShuangpinCollision() {
        XCTAssertEqual(
            RimeStartupSchemaSelector.fallbackSchemaID(
                baseSchemaID: "rime_ice",
                schemeBinding26: "double_pinyin_flypy",
                effectiveSchemaID: "double_pinyin_flypy",
                hostProvenance: .lunaPinyin
            ),
            "luna_pinyin"
        )
        XCTAssertEqual(
            RimeStartupSchemaSelector.fallbackSchemaID(
                baseSchemaID: "luna_pinyin",
                schemeBinding26: "double_pinyin",
                effectiveSchemaID: "double_pinyin",
                hostProvenance: .rimeIce
            ),
            "rime_ice"
        )
    }

    func testMissingAndInvalidProvenanceFailClosedToLuna() {
        XCTAssertEqual(
            RimeStartupSchemaSelector.fallbackSchemaID(
                baseSchemaID: "rime_ice",
                schemeBinding26: "double_pinyin",
                effectiveSchemaID: "double_pinyin",
                hostProvenance: nil
            ),
            "luna_pinyin"
        )
    }

    func testUnavailableEnumerationIsNotTreatedAsCandidateSource() {
        var attempted: [String] = []
        let result = RimeStartupSchemaSelector.select(
            requested: "double_pinyin",
            fallback: "luna_pinyin",
            attempt: { schemaID in
                attempted.append(schemaID)
                return false
            },
            availableSchemaIDs: { ["(未初始化)", "(获取失败)", "(空)"] }
        )

        XCTAssertNil(result.selectedSchemaID)
        XCTAssertFalse(result.usedSchemaEnumeration)
        XCTAssertEqual(attempted, ["double_pinyin", "luna_pinyin"])
    }

    func testParsedSchemaListRejectsPlaceholdersAndKeepsValidIDs() {
        XCTAssertEqual(
            RimeStartupSchemaSelector.parsedSchemaIDs(
                from: "luna_pinyin — Luna, (未初始化), (获取失败), (空)"
            ),
            ["luna_pinyin"]
        )
        XCTAssertTrue(
            RimeStartupSchemaSelector.parsedSchemaIDs(from: "(未初始化)").isEmpty
        )
    }

    func testStartupFallbackPreservesNonShuangpinBehavior() {
        // fog T9 绑定 → rime_ice；无绑定 → base；万象绑定保持自身。
        XCTAssertEqual(
            RimeStartupSchemaSelector.fallbackSchemaID(
                baseSchemaID: "rime_ice",
                schemeBinding26: "t9",
                effectiveSchemaID: "t9",
                hostProvenance: nil
            ),
            "rime_ice"
        )
        XCTAssertEqual(
            RimeStartupSchemaSelector.fallbackSchemaID(
                baseSchemaID: "luna_pinyin",
                schemeBinding26: nil,
                effectiveSchemaID: "luna_pinyin",
                hostProvenance: nil
            ),
            "luna_pinyin"
        )
        XCTAssertEqual(
            RimeStartupSchemaSelector.fallbackSchemaID(
                baseSchemaID: "luna_pinyin",
                schemeBinding26: "wanxiang",
                effectiveSchemaID: "wanxiang",
                hostProvenance: nil
            ),
            "wanxiang"
        )
    }

    func testSelectorNeverReAttemptsUnavailableShuangpinRequest() {
        var attempted: [String] = []
        let result = RimeStartupSchemaSelector.select(
            requested: "double_pinyin_flypy",
            fallback: "luna_pinyin",
            attempt: { id in
                attempted.append(id)
                return id == "luna_pinyin"
            },
            availableSchemaIDs: { ["double_pinyin_flypy", "luna_pinyin", "t9"] }
        )
        XCTAssertEqual(result.selectedSchemaID, "luna_pinyin")
        XCTAssertFalse(result.usedSchemaEnumeration)
        // 只尝试请求一次、回退一次；绝不重试 double_pinyin_flypy。
        XCTAssertEqual(attempted, ["double_pinyin_flypy", "luna_pinyin"])
    }

    func testFlypyShuangpinTypesNihcAfterDeploy() async throws {
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let builtin = repository.appendingPathComponent("Universe Keyboard/RimeBuiltin", isDirectory: true)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-flypy-beh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let shared = root.appendingPathComponent("shared", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.copyItem(at: builtin, to: shared)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)

        _ = try RimeConfigTemplates.materializeShuangpinSchema(
            variant: .flypy,
            baseSchemaID: "luna_pinyin",
            into: shared
        )

        let defaultsURL = shared.appendingPathComponent("default.yaml")
        var defaultText = try String(contentsOf: defaultsURL, encoding: .utf8)
        let start = try XCTUnwrap(defaultText.range(of: "schema_list:\n"))
        let end = try XCTUnwrap(defaultText.range(of: "\nswitcher:"))
        defaultText.replaceSubrange(
            start.lowerBound..<end.lowerBound,
            with: "schema_list:\n  - schema: double_pinyin_flypy\n  - schema: luna_pinyin\n"
        )
        try defaultText.write(to: defaultsURL, atomically: false, encoding: .utf8)

        let deployment = try await RimeDeploymentService().deploy(
            RimeDeploymentRequest(
                mode: .testFixtureMaintenanceOnly,
                sharedDataURL: shared,
                userDataURL: user,
                runtimeSmokeSchemaID: nil
            )
        )
        XCTAssertTrue(deployment.succeeded, deployment.diagnosticMessage)

        let engine = RimeEngineImpl(sharedDataDir: shared.path, userDataDir: user.path)
        defer {
            engine.bridge.clearComposition()
            engine.bridge.finalize()
        }
        XCTAssertTrue(engine.bridge.selectSchema("double_pinyin_flypy"))
        XCTAssertEqual(engine.bridge.currentSchemaID(), "double_pinyin_flypy")

        engine.resetSession()
        var output = RimeOutput()
        for ch in "nihc" {
            output = engine.processKey(String(ch))
        }
        XCTAssertEqual(output.candidates.first?.text, "你好")
    }

    func testFlypyShuangpinSimplifiesTraditionalCandidatesAfterDeploy() async throws {
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let builtin = repository.appendingPathComponent("Universe Keyboard/RimeBuiltin", isDirectory: true)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-flypy-simp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let shared = root.appendingPathComponent("shared", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.copyItem(at: builtin, to: shared)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)

        _ = try RimeConfigTemplates.materializeShuangpinSchema(
            variant: .flypy,
            baseSchemaID: "luna_pinyin",
            into: shared
        )

        let defaultsURL = shared.appendingPathComponent("default.yaml")
        var defaultText = try String(contentsOf: defaultsURL, encoding: .utf8)
        let start = try XCTUnwrap(defaultText.range(of: "schema_list:\n"))
        let end = try XCTUnwrap(defaultText.range(of: "\nswitcher:"))
        defaultText.replaceSubrange(
            start.lowerBound..<end.lowerBound,
            with: "schema_list:\n  - schema: double_pinyin_flypy\n  - schema: luna_pinyin\n"
        )
        try defaultText.write(to: defaultsURL, atomically: false, encoding: .utf8)

        let deployment = try await RimeDeploymentService().deploy(
            RimeDeploymentRequest(
                mode: .testFixtureMaintenanceOnly,
                sharedDataURL: shared,
                userDataURL: user,
                runtimeSmokeSchemaID: nil
            )
        )
        XCTAssertTrue(deployment.succeeded, deployment.diagnosticMessage)

        let engine = RimeEngineImpl(sharedDataDir: shared.path, userDataDir: user.path)
        defer {
            engine.bridge.clearComposition()
            engine.bridge.finalize()
        }
        XCTAssertTrue(engine.bridge.selectSchema("double_pinyin_flypy"))
        XCTAssertEqual(engine.bridge.currentSchemaID(), "double_pinyin_flypy")

        engine.resetSession()
        var output = RimeOutput()
        for ch in "ge" {
            output = engine.processKey(String(ch))
        }
        XCTAssertEqual(output.candidates.first?.text, "个")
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
private func withCapturedLogger<T>(
    _ body: (Logger) async throws -> T
) async throws -> T {
    let capture = makeCaptureLogger()
    let original = Logger.shared
    Logger.replaceSharedForTesting(capture)
    defer { Logger.replaceSharedForTesting(original) }
    return try await body(capture)
}
