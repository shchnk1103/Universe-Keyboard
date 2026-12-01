import Foundation
import KeyboardCore
import XCTest

@testable import Universe_Keyboard

/// PB-DIAG-FORMATTER-SCHEMA-RENDER-001：证据页必须把 `schema_switch.anchored` 的
/// 锚点字段展开，否则 Human 只能看到光秃秃的事件码，无法判断引擎实际采纳了哪个方案。
///
/// 断言的是**渲染结果**（格式化后的整行文本），不是中间 token 元组——只有结果断言
/// 才能证明证据页真的会显示这些字段。
@MainActor
final class DiagnosticsSchemaSwitchDisplayTests: XCTestCase {
    /// 构造一条只带 schema-switch 锚点载荷的事件（`DiagnosticEvent` 的 init 会校验
    /// 载荷与 code 匹配、且载荷自身合法，所以每种 outcome 都要给合法组合）。
    private func makeEvent(
        _ anchor: DiagnosticEvent.SchemaSwitchAnchor
    ) -> DiagnosticEvent {
        DiagnosticEvent(
            utcTimestamp: Date(timeIntervalSince1970: 0),
            monotonicNanoseconds: 1,
            origin: .mainApp,
            processInstanceID: UUID(),
            localSequence: 1,
            code: .schemaSwitchAnchored,
            level: .info,
            category: .display,
            schemaSwitchPayload: .anchor(anchor)
        )
    }

    /// 红测起点：切到引擎实际采纳的方案与请求不一致时，证据页必须能读出 stage 与 outcome。
    func testDegradedStartupSelectionRendersStageAndOutcome() {
        let line = DiagnosticsEventDisplayFormatter.line(
            makeEvent(
                .init(
                    operationID: UUID(),
                    stage: .startupSelection,
                    outcome: .degraded,
                    requestedSchema: .rimeIce,
                    realizedSchema: .lunaPinyin
                )
            )
        )

        XCTAssertTrue(line.contains("schema_switch.anchored"))
        XCTAssertTrue(
            line.contains("stage=startup_selection outcome=degraded"),
            "证据页必须展开 stage/outcome，实际：\(line)"
        )
        // 两个方案 id 都要能看到，才能判断「请求的」和「实际采纳的」差在哪。
        XCTAssertTrue(line.contains("requested=rime_ice"), "实际：\(line)")
        XCTAssertTrue(line.contains("realized=luna_pinyin"), "实际：\(line)")
    }

    /// 五种 outcome 逐一渲染，且在 materialize 阶段——覆盖「与 startupSelection 不同的 stage」。
    func testAllOutcomesRenderAtMaterializeStage() {
        let anchors: [(DiagnosticEvent.SchemaSwitchOutcome, DiagnosticEvent.SchemaSwitchAnchor)] = [
            (
                .started,
                .init(
                    operationID: UUID(), stage: .materialize, outcome: .started,
                    requestedSchema: .wanxiang)
            ),
            (
                .succeeded,
                .init(
                    operationID: UUID(), stage: .materialize, outcome: .succeeded,
                    requestedSchema: .wanxiang, realizedSchema: .wanxiang)
            ),
            (
                .skipped,
                .init(
                    operationID: UUID(), stage: .materialize, outcome: .skipped,
                    requestedSchema: .rimeIce, skipReason: .deploymentInFlight)
            ),
            (
                .degraded,
                .init(
                    operationID: UUID(), stage: .materialize, outcome: .degraded,
                    requestedSchema: .rimeIce, realizedSchema: .t9)
            ),
            (
                .failed,
                .init(
                    operationID: UUID(), stage: .materialize, outcome: .failed,
                    requestedSchema: .rimeIce, failure: .materializeWriteFailed)
            ),
        ]

        for (expected, anchor) in anchors {
            let line = DiagnosticsEventDisplayFormatter.line(makeEvent(anchor))
            XCTAssertTrue(
                line.contains("stage=materialize outcome=\(expected.rawValue)"),
                "outcome \(expected.rawValue) 未展开，实际：\(line)"
            )
        }
    }

    /// 缺失的 schema id 渲染成 `-`，不能整段消失。
    ///
    /// 这是**有意偏离**本 formatter「缺席可选字段就整段省略」的既有写法：
    /// `requested` / `realized` 必须成对出现，读者才能分清「字段缺席」与「不适用」。
    func testMissingSchemaIDsRenderAsDash() {
        let line = DiagnosticsEventDisplayFormatter.line(
            makeEvent(
                .init(
                    operationID: UUID(), stage: .startupSelection, outcome: .started)
            )
        )

        XCTAssertTrue(line.contains("requested=-"), "实际：\(line)")
        XCTAssertTrue(line.contains("realized=-"), "实际：\(line)")
    }

    /// skipReason / failure 只在存在时出现，且渲染闭合枚举的 raw value。
    func testSkipReasonAndFailureRenderRawValues() {
        let skipped = DiagnosticsEventDisplayFormatter.line(
            makeEvent(
                .init(
                    operationID: UUID(), stage: .materialize, outcome: .skipped,
                    requestedSchema: .rimeIce, skipReason: .pendingMismatch)
            )
        )
        XCTAssertTrue(skipped.contains("skip_reason=pending_mismatch"), "实际：\(skipped)")

        let failed = DiagnosticsEventDisplayFormatter.line(
            makeEvent(
                .init(
                    operationID: UUID(), stage: .startupSelection, outcome: .failed,
                    failure: .noSelectableSchema)
            )
        )
        XCTAssertTrue(failed.contains("failure=no_selectable_schema"), "实际：\(failed)")
        // 失败的锚点没有 skipReason，不能凭空出现。
        XCTAssertFalse(failed.contains("skip_reason="), "实际：\(failed)")
    }

    /// 守卫：缺席的 schema id 渲染成 `-` 是**有意偏离**本 formatter 的既有写法，
    /// 不是继承来的约定。上一轮提交把 `-` 描述成与既有写法一致，被质检判为阻断项；
    /// 这条断言把措辞钉在源码里——说法一旦回潮，测试立刻变红。
    ///
    /// 读的是源码文件本身（用 `#filePath` 定位仓库根），因为本轮要守的就是注释文字，
    /// 而注释没有任何运行时行为可以断言。
    func testFormatterProseCallsDashADeliberateDeviation() throws {
        let repoRoot =
            URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // UniverseKeyboardTests/
            .deletingLastPathComponent()  // 仓库根
        let source = try String(
            contentsOf: repoRoot.appendingPathComponent(
                "Universe Keyboard/Views/Diagnostics/DiagnosticsLogSource.swift"),
            encoding: .utf8
        )

        // 反面：不能再把 `-` 说成沿用既有约定（中英文两种写法都算回潮）。
        XCTAssertFalse(
            source.contains("既有约定"),
            "formatter 源码仍在声称 `-` 沿用既有约定"
        )
        XCTAssertFalse(
            source.contains("existing formatter convention"),
            "formatter 源码仍在声称 `-` 沿用既有约定（英文）"
        )

        // 正面：必须写明这是有意偏离，并点名受影响的两个字段，读者才知道偏差在哪。
        let declaresDeviation =
            source.contains("有意偏离") || source.contains("deliberate deviation")
        XCTAssertTrue(declaresDeviation, "必须写明 `-` 是有意偏离既有写法")
        XCTAssertTrue(source.contains("requested"), "声明需点名受影响的字段")
    }
}
