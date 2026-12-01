import Foundation
import XCTest

@testable import KeyboardCore
@testable import RimeBridge

/// 简繁总开关（App Group UserDefaults 键 `rime_simplification`）必须对双拼方案同样生效。
///
/// 双拼 schema 由内置模板 `RimeConfigTemplates.shuangpinSchema` 生成，简繁开关写作
/// `states: [ 漢字, 汉字 ]`、`reset: 1`（默认简体）。`FIX-001` 之前
/// `schemaSwitchTargets` 没有双拼，双拼的 custom.yaml 根本不会生成，于是切换简繁时
/// 双拼方案不跟着变。
final class DoublePinyinSimplificationSwitchTests: XCTestCase {
    // MARK: - Fixtures

    /// 已安装运行时 + 两个双拼 schema 均已物化（与真机主 App 落盘后的一致状态）。
    private func makeFixture(
        simplified: Bool
    ) throws -> (rimeRoot: URL, defaults: UserDefaults, suite: String) {
        let runtime = try RimeBuiltinResourceInstallerTests.makeInstalledRuntimeFixture()
        let shared = runtime.rimeRoot.appendingPathComponent("shared", isDirectory: true)
        for variant in RimeShuangpinVariant.allCases {
            _ = try RimeConfigTemplates.materializeShuangpinSchema(
                variant: variant,
                baseSchemaID: "luna_pinyin",
                into: shared
            )
        }
        let suite = "uk.dp-simplification.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set("luna_pinyin", forKey: "rime_active_schema")
        defaults.set(simplified, forKey: "rime_simplification")
        return (runtime.rimeRoot, defaults, suite)
    }

    private func readCustomYaml(schemaID: String, rimeRoot: URL) -> String? {
        let url =
            rimeRoot
            .appendingPathComponent("user", isDirectory: true)
            .appendingPathComponent("\(schemaID).custom.yaml")
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private func cleanup(_ fixture: (rimeRoot: URL, defaults: UserDefaults, suite: String)) {
        fixture.defaults.removePersistentDomain(forName: fixture.suite)
        try? FileManager.default.removeItem(at: fixture.rimeRoot.deletingLastPathComponent())
    }

    // MARK: - 简体（reset: 1）

    func testSimplifiedSettingWritesResetToOneForBothDoublePinyinOverlays() throws {
        let fixture = try makeFixture(simplified: true)
        defer { cleanup(fixture) }

        XCTAssertTrue(
            RimeConfigManager.syncCustomYamlFiles(defaults: fixture.defaults, rimeRoot: fixture.rimeRoot)
        )

        for variant in RimeShuangpinVariant.allCases {
            let yaml = try XCTUnwrap(
                readCustomYaml(schemaID: variant.schemaID, rimeRoot: fixture.rimeRoot),
                "\(variant.schemaID).custom.yaml 未生成"
            )
            // 模板里 simplification 是第 2 个开关（下标 1），简体 = states 中的「汉字」下标 1。
            XCTAssertTrue(yaml.contains("\"switches/@1/reset\": 1"), "\(variant.schemaID):\n\(yaml)")
        }
    }

    // MARK: - 繁体（reset: 0）

    func testTraditionalSettingWritesResetToZeroForBothDoublePinyinOverlays() throws {
        let fixture = try makeFixture(simplified: false)
        defer { cleanup(fixture) }

        XCTAssertTrue(
            RimeConfigManager.syncCustomYamlFiles(defaults: fixture.defaults, rimeRoot: fixture.rimeRoot)
        )

        for variant in RimeShuangpinVariant.allCases {
            let yaml = try XCTUnwrap(
                readCustomYaml(schemaID: variant.schemaID, rimeRoot: fixture.rimeRoot),
                "\(variant.schemaID).custom.yaml 未生成"
            )
            XCTAssertTrue(yaml.contains("\"switches/@1/reset\": 0"), "\(variant.schemaID):\n\(yaml)")
            XCTAssertFalse(yaml.contains("\"switches/@1/reset\": 1"), "\(variant.schemaID):\n\(yaml)")
        }
    }
}
