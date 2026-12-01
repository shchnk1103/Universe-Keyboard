import Foundation
import XCTest

import struct os.OSAllocatedUnfairLock

@testable import KeyboardCore
@testable import RimeBridge

/// REL-105-D3A（G-A1/G-A3）：schema_list_append 锚点、启动选择锚点构造器
/// 与「realized ≠ requested」mismatch 状态。
final class SchemaSwitchAnchorTests: XCTestCase {
    // MARK: - Sink capture fixture

    private final class AnchorCapture: Sendable {
        let lock = OSAllocatedUnfairLock<[(DiagnosticEvent.SchemaSwitchPayload, Logger.Level)]>(
            initialState: [])
        var events: [(payload: DiagnosticEvent.SchemaSwitchPayload, level: Logger.Level)] {
            lock.withLock { $0.map { ($0.0, $0.1) } }
        }

        func append(_ payload: DiagnosticEvent.SchemaSwitchPayload, _ level: Logger.Level) {
            lock.withLock { $0.append((payload, level)) }
        }
    }

    /// Installs a capture handler and returns the previous handler for restore.
    private func installCapture() -> (capture: AnchorCapture, restore: () -> Void) {
        let capture = AnchorCapture()
        let previous = RimeSchemaSwitchAnchorSink.shared.install { payload, level in
            capture.append(payload, level)
        }
        return (capture, { RimeSchemaSwitchAnchorSink.shared.install(previous) })
    }

    // MARK: - Sink 转发

    func testSinkForwardsPayloadAndLevelToInstalledHandler() {
        let (capture, restore) = installCapture()
        defer { restore() }
        let payload = DiagnosticEvent.SchemaSwitchPayload.anchor(
            .init(
                operationID: UUID(),
                stage: .deploymentTrigger,
                outcome: .skipped,
                skipReason: .deploymentInFlight
            )
        )
        RimeSchemaSwitchAnchorSink.shared.emit(payload, level: .warning)
        XCTAssertEqual(capture.events.count, 1)
        XCTAssertEqual(capture.events[0].payload, payload)
        XCTAssertEqual(capture.events[0].level, .warning)
    }

    // MARK: - G-A1：schema_list_append / schema_list_skip 锚点

    private func makeSyncFixture(
        binding26: String?,
        materializeVariant: RimeShuangpinVariant? = nil,
        pendingSchemaID: String? = nil
    ) throws -> (rimeRoot: URL, defaults: UserDefaults, suite: String) {
        let runtime = try RimeBuiltinResourceInstallerTests.makeInstalledRuntimeFixture()
        if let materializeVariant {
            _ = try RimeConfigTemplates.materializeShuangpinSchema(
                variant: materializeVariant,
                baseSchemaID: "luna_pinyin",
                into: runtime.rimeRoot.appendingPathComponent("shared", isDirectory: true)
            )
        }
        let suite = "uk.schema-anchor.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set("luna_pinyin", forKey: "rime_active_schema")
        if let binding26 {
            defaults.set(binding26, forKey: KeyboardLayoutSettingsKey.schemeBinding26)
        }
        return (runtime.rimeRoot, defaults, suite)
    }

    private func schemaListAnchors(in capture: AnchorCapture) -> [DiagnosticEvent.SchemaSwitchAnchor] {
        capture.events.compactMap { entry in
            if case .anchor(let anchor) = entry.payload, anchor.stage == .schemaListAppend {
                return anchor
            }
            return nil
        }
    }

    func testSchemaListAppendEmitsSucceededAnchor() throws {
        let (capture, restore) = installCapture()
        defer { restore() }
        let (rimeRoot, defaults, suite) = try makeSyncFixture(
            binding26: "double_pinyin_flypy",
            materializeVariant: .flypy
        )
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: rimeRoot.deletingLastPathComponent())
        }

        XCTAssertTrue(RimeConfigManager.syncCustomYamlFiles(defaults: defaults, rimeRoot: rimeRoot))

        let anchors = schemaListAnchors(in: capture)
        XCTAssertEqual(anchors.count, 1, String(describing: capture.events.count))
        XCTAssertEqual(anchors[0].outcome, .succeeded)
        XCTAssertEqual(anchors[0].requestedSchema, .doublePinyinFlypy)
    }

    func testSchemaListSkipWithoutMaterializedFileEmitsSkippedAnchor() throws {
        let (capture, restore) = installCapture()
        defer { restore() }
        let (rimeRoot, defaults, suite) = try makeSyncFixture(
            binding26: "double_pinyin_flypy",
            materializeVariant: nil
        )
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: rimeRoot.deletingLastPathComponent())
        }

        XCTAssertTrue(RimeConfigManager.syncCustomYamlFiles(defaults: defaults, rimeRoot: rimeRoot))

        let anchors = schemaListAnchors(in: capture)
        XCTAssertEqual(anchors.count, 1)
        XCTAssertEqual(anchors[0].outcome, .skipped)
        XCTAssertEqual(anchors[0].skipReason, .materializedFileMissing)
    }

    func testSchemaListSkipWithDifferentPendingSwitchEmitsPendingMismatchAnchor() throws {
        let (capture, restore) = installCapture()
        defer { restore() }
        let (rimeRoot, defaults, suite) = try makeSyncFixture(
            binding26: "double_pinyin_flypy",
            materializeVariant: nil,
            pendingSchemaID: "double_pinyin"
        )
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: rimeRoot.deletingLastPathComponent())
        }

        XCTAssertTrue(
            RimeConfigManager.syncCustomYamlFiles(
                defaults: defaults,
                rimeRoot: rimeRoot,
                pendingSchemaID: "double_pinyin"
            )
        )

        let anchors = schemaListAnchors(in: capture)
        XCTAssertEqual(anchors.count, 1)
        XCTAssertEqual(anchors[0].outcome, .skipped)
        XCTAssertEqual(anchors[0].skipReason, .pendingMismatch)
    }

    // MARK: - G-A3：startup selection 锚点构造器（纯函数）

    func testStartupSelectionAnchorSucceededWhenSelectedMatchesRequested() throws {
        let (payload, level) = RimeStartupSchemaSelector.startupSelectionAnchor(
            requestedSchemaID: "double_pinyin_flypy",
            selectedSchemaID: "double_pinyin_flypy"
        )
        XCTAssertEqual(level, .info)
        guard case .anchor(let anchor) = payload else {
            return XCTFail("expected anchor payload")
        }
        XCTAssertEqual(anchor.stage, .startupSelection)
        XCTAssertEqual(anchor.outcome, .succeeded)
        XCTAssertEqual(anchor.requestedSchema, .doublePinyinFlypy)
        XCTAssertEqual(anchor.realizedSchema, .doublePinyinFlypy)
    }

    func testStartupSelectionAnchorDegradedWhenFallbackSelected() throws {
        let (payload, level) = RimeStartupSchemaSelector.startupSelectionAnchor(
            requestedSchemaID: "double_pinyin_flypy",
            selectedSchemaID: "luna_pinyin"
        )
        XCTAssertEqual(level, .warning)
        guard case .anchor(let anchor) = payload else {
            return XCTFail("expected anchor payload")
        }
        XCTAssertEqual(anchor.outcome, .degraded)
        XCTAssertEqual(anchor.requestedSchema, .doublePinyinFlypy)
        XCTAssertEqual(anchor.realizedSchema, .lunaPinyin)
    }

    func testStartupSelectionAnchorFailedWhenNothingSelectable() throws {
        let (payload, level) = RimeStartupSchemaSelector.startupSelectionAnchor(
            requestedSchemaID: "double_pinyin_flypy",
            selectedSchemaID: nil
        )
        XCTAssertEqual(level, .error)
        guard case .anchor(let anchor) = payload else {
            return XCTFail("expected anchor payload")
        }
        XCTAssertEqual(anchor.outcome, .failed)
        XCTAssertEqual(anchor.failure, .noSelectableSchema)
        XCTAssertNil(anchor.realizedSchema)
    }

    func testStartupSelectionAnchorOmitsUnknownIDsInsteadOfInvalidDegradedAnchor() throws {
        let (payload, level) = RimeStartupSchemaSelector.startupSelectionAnchor(
            requestedSchemaID: "unknown_requested_schema",
            selectedSchemaID: "unknown_realized_schema"
        )
        XCTAssertEqual(level, .warning)
        guard case .anchor(let anchor) = payload else {
            return XCTFail("expected anchor payload")
        }
        XCTAssertTrue(anchor.isValid, "unknown IDs must not create an invalid degraded payload")
        XCTAssertNil(anchor.requestedSchema)
        XCTAssertNil(anchor.realizedSchema)
        XCTAssertEqual(anchor.outcome, .succeeded)
        XCTAssertNil(anchor.failure)
    }

    func testStartupSelectionLineCannotNameAnUnrepresentableRealizedSchema() throws {
        let (payload, level) = RimeStartupSchemaSelector.startupSelectionAnchor(
            requestedSchemaID: "double_pinyin_flypy",
            selectedSchemaID: "custom_unlisted_schema"
        )
        XCTAssertEqual(level, .warning)
        guard case .anchor(let anchor) = payload else {
            return XCTFail("expected anchor payload")
        }
        XCTAssertTrue(anchor.isValid)
        XCTAssertEqual(anchor.stage, .startupSelection)
        XCTAssertEqual(anchor.outcome, .succeeded)
        XCTAssertEqual(anchor.requestedSchema, .doublePinyinFlypy)
        XCTAssertNil(anchor.realizedSchema)
        XCTAssertNil(anchor.failure)
    }

    // MARK: - G-A3：realized ≠ requested 可观察 mismatch 状态

    func testFallbackSelectionPublishesMismatchAgainstRequested() throws {
        let requested = RimeRuntimeSelection(
            baseSchemaID: "luna_pinyin",
            layoutStyle: .twentySixKey,
            t9ReadinessMatched: false,
            schemeBinding26: "double_pinyin_flypy",
            schemeBinding9: nil
        )
        XCTAssertEqual(requested.effectiveSchemaID, "double_pinyin_flypy")

        // 引擎启动 select 失败、回退宿主全拼：actual ≠ requested → 必须 publish mismatch。
        let mismatch = RealizedSchemaMismatch.evaluate(
            requestedSchemaID: requested.effectiveSchemaID,
            actualSchemaID: "luna_pinyin"
        )
        let evaluated = try XCTUnwrap(mismatch, "fallback realized selection must publish a mismatch")
        XCTAssertEqual(evaluated.requestedSchemaID, "double_pinyin_flypy")
        XCTAssertEqual(evaluated.realizedSchemaID, "luna_pinyin")

        // 请求与实际一致时不得发布 mismatch（避免常态噪音）。
        XCTAssertNil(
            RealizedSchemaMismatch.evaluate(
                requestedSchemaID: requested.effectiveSchemaID,
                actualSchemaID: "double_pinyin_flypy"
            )
        )

        // 一无所选（fail-closed 发布）同样是 mismatch：realized 缺失。
        let failClosed = try XCTUnwrap(
            RealizedSchemaMismatch.evaluate(
                requestedSchemaID: requested.effectiveSchemaID,
                actualSchemaID: nil
            )
        )
        XCTAssertNil(failClosed.realizedSchemaID)
    }
}
