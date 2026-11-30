import KeyboardCore
import SwiftUI
import XCTest

@testable import Universe_Keyboard

/// REL-105-D3B-HAPTIC-DIAG-FIX-001：触觉路径诊断埋点测试（仅埋点，零行为变更）。
@MainActor
final class HapticDiagnosticsTests: XCTestCase {
    /// 可注入 spy：记录全部发射调用（测试进程内无 journal 写盘）。
    private final class SpyHapticDiagnostics: HapticDiagnosing, @unchecked Sendable {
        struct Record: Equatable {
            let kind: String
            let intensityPercent: Int?
            let styleOrdinal: Int?
        }

        private(set) var records: [Record] = []

        func recordCompletionCommit(intensityPercent: Int) {
            records.append(
                Record(kind: "commit", intensityPercent: intensityPercent, styleOrdinal: nil))
        }

        func recordSilentGateDisabled() {
            records.append(Record(kind: "silent_gate", intensityPercent: nil, styleOrdinal: nil))
        }

        func recordCompletionImpact(styleOrdinal: Int, intensityPercent: Int) {
            records.append(
                Record(kind: "impact", intensityPercent: intensityPercent, styleOrdinal: styleOrdinal))
        }
    }

    /// commitIntensity 入口事件必须携带强度百分比（0.25 → 25）。
    func testCommitEntryEventCarriesIntensityPercent() {
        let spy = SpyHapticDiagnostics()
        FeedbackHapticCommitDiagnoser(diagnostics: spy).entry(clampedIntensity: 0.25)
        XCTAssertEqual(
            spy.records,
            [SpyHapticDiagnostics.Record(kind: "commit", intensityPercent: 25, styleOrdinal: nil)])
    }

    /// 入口强度必须先 clamp：越界值收敛到 0–100。
    func testCommitEntryEventClampsOutOfRangeIntensity() {
        let spy = SpyHapticDiagnostics()
        FeedbackHapticCommitDiagnoser(diagnostics: spy).entry(clampedIntensity: 1.7)
        FeedbackHapticCommitDiagnoser(diagnostics: spy).entry(clampedIntensity: -3)
        XCTAssertEqual(
            spy.records.map(\.intensityPercent), [100, 0],
            "越界强度必须被 clamp 到 0–100 再入事件")
    }

    /// 静默门退出事件必须携带 reason=haptic_disabled（0.25-linear 补全路径
    /// 在开关关闭时退出、不尝试震动的唯一信号）。
    func testSilentGateExitCarriesReason() {
        let spy = SpyHapticDiagnostics()
        FeedbackHapticCommitDiagnoser(diagnostics: spy).silentGate()
        XCTAssertEqual(spy.records.count, 1)
        XCTAssertEqual(spy.records[0].kind, "silent_gate")
    }

    /// completionHaptic 调用必须发 impactOccurred 事件，强度为渲染强度
    /// （0.25-linear 补全映射），样式序数与硬件样式一致。
    func testCompletionHapticFiresImpactEventWithRenderedIntensityAndStyle() {
        let spy = SpyHapticDiagnostics()
        let coordinator = FeedbackPreviewCoordinator(diagnostics: spy)
        let strength = 0.25
        coordinator.completionHaptic(selectedStrength: strength)

        let rendered = FeedbackCompletionFeedback.hapticRenderIntensity(for: strength)
        XCTAssertEqual(spy.records.count, 1, "拖动结束补全触觉必须恰好发一次事件（绕过节流）")
        XCTAssertEqual(spy.records[0].kind, "impact")
        XCTAssertEqual(
            spy.records[0].intensityPercent,
            Int((rendered * 100).rounded()),
            "事件强度必须是渲染强度而非选中强度")
        XCTAssertEqual(
            spy.records[0].styleOrdinal,
            KeyboardFeedbackIntensity.hardwareStyle(for: rendered).diagnosticOrdinal,
            "事件样式序数必须与实际生成器样式一致")
    }

    /// 强度 0.25 渲染后落在 light 档（最低亮 tick 契约）。
    func testCompletionHapticMinimumStaysLightStyle() {
        let spy = SpyHapticDiagnostics()
        let coordinator = FeedbackPreviewCoordinator(diagnostics: spy)
        coordinator.completionHaptic(selectedStrength: 0.0)
        XCTAssertEqual(spy.records[0].styleOrdinal, 1, "最小强度必须仍是 light（never silent 契约）")
    }
}
