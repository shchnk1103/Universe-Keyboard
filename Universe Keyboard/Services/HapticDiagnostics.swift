import Foundation
import KeyboardCore

/// REL-105-D3B（仅埋点，零行为变更）：触觉路径诊断发射协议。
///
/// ADR 0027 journal-pipe：热路径只构造 value-type 字段并投入 ingress，
/// 不读取 App Group、JSON 或文件系统；journal 不可用与背压绝不参与
/// 触觉控制流。全部字段均为受控枚举值（ADR 0027 字段审查）。
protocol HapticDiagnosing: Sendable {
    /// commitIntensity 入口事件（强度百分比 0–100）。
    func recordCompletionCommit(intensityPercent: Int)
    /// commitIntensity 在静默门（haptic 开关关闭）退出的终止事件。
    func recordSilentGateDisabled()
    /// 预览协调器 impactOccurred 调用事件（样式序数 + 强度百分比）。
    func recordCompletionImpact(styleOrdinal: Int, intensityPercent: Int)
}

/// Main-App 适配器：REL-105-D3B 触觉诊断（RimeSyncDiagnostics 同构）。
nonisolated final class HapticDiagnostics: HapticDiagnosing, Sendable {
    static let live = HapticDiagnostics()

    private let runtime: DiagnosticsJournalRuntime

    init(
        runtime: DiagnosticsJournalRuntime? = nil,
        lifecycle: DiagnosticsProcessLifecycle = DiagnosticsAppLifecycle.shared
    ) {
        self.runtime =
            runtime
            ?? DiagnosticsJournalRuntime(
                origin: .mainApp,
                isMainAppWriter: true,
                rootURL: {
                    FileManager.default
                        .containerURL(
                            forSecurityApplicationGroupIdentifier: SchemaManager.appGroupID
                        )?
                        .appendingPathComponent("Diagnostics/v1", isDirectory: true)
                },
                isCategoryEnabled: Logger.isLiveCategoryEnabled,
                writerVersion: .pairedBuild
            )
        lifecycle.register(self.runtime)
    }

    func recordCompletionCommit(intensityPercent: Int) {
        runtime.record(
            code: .hapticCompletionCommit,
            category: .display,
            fields: [.count(.hapticIntensityPercent, intensityPercent)]
        )
    }

    func recordSilentGateDisabled() {
        runtime.record(
            code: .hapticSilentGate,
            category: .display,
            fields: [.reason(.hapticDisabled)]
        )
    }

    func recordCompletionImpact(styleOrdinal: Int, intensityPercent: Int) {
        runtime.record(
            code: .hapticCompletionImpact,
            category: .display,
            fields: [
                .count(.hapticStyleOrdinal, styleOrdinal),
                .count(.hapticIntensityPercent, intensityPercent),
            ]
        )
    }
}

/// REL-105-D3B: commitIntensity 侧的埋点小助手（可注入 spy 以便单测），
/// 与 FeedbackHapticReset 同风格：视图逻辑薄、事件构造可直测。
struct FeedbackHapticCommitDiagnoser: Sendable {
    let diagnostics: any HapticDiagnosing

    /// 拖动结束提交入口：clamped 强度转整数百分比后发入口事件。
    func entry(clampedIntensity: Double) {
        diagnostics.recordCompletionCommit(
            intensityPercent: Self.percent(from: clampedIntensity))
    }

    /// 静默门退出：haptic 开关关闭，未尝试任何震动。
    func silentGate() {
        diagnostics.recordSilentGateDisabled()
    }

    /// 0–1 强度 → 0–100 整数百分比（四舍五入，content-free）。
    static func percent(from clamped: Double) -> Int {
        Int((KeyboardFeedbackIntensity.clamped(clamped) * 100).rounded())
    }
}
