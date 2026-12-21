import KeyboardCore
import SwiftUI

/// 主 App 的节日飘雪层（v4 配色）。
///
/// 设计约束（Human 2026-12-21 确认）：
/// - 全 App 只有这一层装饰，挂在根视图上，切 Tab 不重建、不中断。
/// - 颜色按 v4：深色用星芒金；浅色用深松绿低透明度
///   （金色在米白底上只有约 1.2:1，等于看不见，因此浅色不采用金色）。
/// - 不拦截点击、不参与无障碍；「减弱动态效果」时静止；App 退到后台暂停。
/// - 节日不生效时整层不渲染，零开销。
struct SeasonalSnowOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private static let flakeCount = 24
    /// 固定种子：每次启动同一时刻飘出同样的雪，方便截图比对。
    private static let seed: UInt64 = 0x4C_53_31

    private var seasonal: AppSeasonalState { .shared }

    /// 只有前台才让时间轴走动，避免后台白耗电。
    private var isRunning: Bool { seasonal.isActive && scenePhase == .active }

    var body: some View {
        if seasonal.isActive {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !isRunning)) { timeline in
                SeasonalSnowCanvas(
                    date: timeline.date,
                    reduceMotion: reduceMotion,
                    isDark: colorScheme == .dark,
                    seed: Self.seed,
                    flakeCount: Self.flakeCount
                )
                .allowsHitTesting(false)
                .compositingGroup()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// 单片雪花：参数全部由种子 + 序号派生，不依赖任何可变状态。
private struct SeasonalSnowFlake {
    let baseX: Double
    let size: Double
    let fallSpeed: Double
    let sway: Double
    let swayFrequency: Double
    let phase: Double
    let opacity: Double

    init(id: Int, seed: UInt64) {
        // SplitMix64：小的确定性散列，不引入随机数框架。
        func next(_ state: inout UInt64) -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        var state = seed &* UInt64(id &+ 1)
        self.baseX = Double(next(&state) % 10_000) / 10_000
        self.size = 3.5 + Double(next(&state) % 10_000) / 10_000 * 5  // 3.5–8.5pt
        self.fallSpeed = 0.045 + Double(next(&state) % 10_000) / 10_000 * 0.045
        self.sway = 0.01 + Double(next(&state) % 10_000) / 10_000 * 0.035
        self.swayFrequency = 0.12 + Double(next(&state) % 10_000) / 10_000 * 0.22
        self.phase = Double(next(&state) % 10_000) / 10_000 * 6.28
        self.opacity = 0.10 + Double(next(&state) % 10_000) / 10_000 * 0.18  // 0.10–0.28
    }
}

private struct SeasonalSnowCanvas: View {
    let date: Date
    let reduceMotion: Bool
    let isDark: Bool
    let seed: UInt64
    let flakeCount: Int

    /// 深色底色上金色才看得清；浅色米白底改用深松绿低透明度。
    private var flakeColor: Color {
        AppSeasonalToken.color(isDark ? SeasonalTheme.starGold : SeasonalTheme.deepPine)
    }

    var body: some View {
        GeometryReader { proxy in
            let flakes = (0..<flakeCount).map { SeasonalSnowFlake(id: $0, seed: seed) }
            let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            ForEach(0..<flakes.count, id: \.self) { index in
                let flake = flakes[index]
                let x =
                    flake.baseX
                    + sin(t * flake.swayFrequency * 2 * .pi + flake.phase) * flake.sway
                let progress = (t * flake.fallSpeed).truncatingRemainder(dividingBy: 1.2) / 1.2
                Circle()
                    .fill(flakeColor)
                    .frame(width: flake.size, height: flake.size)
                    .opacity(flake.opacity)
                    .blur(radius: flake.size * 0.15)
                    .position(x: x * proxy.size.width, y: progress * proxy.size.height)
            }
        }
        .drawingGroup()
        .ignoresSafeArea()
    }
}
