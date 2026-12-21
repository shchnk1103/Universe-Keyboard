import Foundation
import KeyboardCore
import Observation
import SwiftUI
import UIKit

/// 主 App 侧唯一的节日主题状态来源（v4 批次）。
///
/// 为什么要有它：之前首页用 `@AppStorage` 触发、其它地方各自现算
/// `AppSeasonalPreference.isActive()`，开关拨完后不同控件会分先后刷新，
/// 出现「火焰变了、底色没变」这种半截状态。现在所有视图只读这里的
/// `isActive`，开关写存储后同一帧内 `refresh()`，整个 App 一起变。
///
/// 键盘扩展是独立进程，读不到这个对象；它继续在每次出现时读 App Group 快照。
@MainActor
@Observable
final class AppSeasonalState {
    static let shared = AppSeasonalState()

    private let defaults: UserDefaults?

    /// 用户存的原始选择（on / off / unset），用于开关的显示与状态说明。
    private(set) var storedChoice: SeasonalTheme.Choice = .unset
    /// DEBUG 预览开关是否打开（Release 恒为 false）。
    private(set) var isPreviewForced = false
    /// 最终是否生效：窗口内，或 DEBUG 预览强制。
    private(set) var isActive = false

    init(defaults: UserDefaults? = UserDefaults(suiteName: universeAppGroupID)) {
        self.defaults = defaults
        // 调试预览：启动环境变量要求强制时，先把它同步进 App Group，
        // 键盘扩展才会跟着一起进预览态。Release 下这一步是空操作。
        SeasonalTheme.mirrorPreviewEnvironment(defaults)
        refresh()
    }

    /// 重新求值。回到前台、进入设置页、拨动开关时调用。
    func refresh(now: Date = .now) {
        storedChoice = SeasonalTheme.choice(from: defaults)
        isPreviewForced = SeasonalTheme.isPreviewForced(defaults)
        isActive = SeasonalTheme.isActive(
            stored: storedChoice, previewForced: isPreviewForced, at: now)
    }

    /// 开关显示值：只有「明确关闭」才显示关，未设置按设计显示为开。
    var isThemeSwitchOn: Bool {
        storedChoice != .off
    }

    /// 当天是否在节日窗口内（12-22...12-28，北京时间）。
    var isWithinWindow: Bool {
        SeasonalTheme.isInWindow(.now)
    }

    func setThemeEnabled(_ enabled: Bool) {
        defaults?.set(enabled, forKey: SeasonalTheme.storageKey)
        refresh()
    }

    #if DEBUG
        /// 仅调试构建可用：窗口外也能预览整套节日外观。
        func setPreviewForced(_ forced: Bool) {
            defaults?.set(forced, forKey: SeasonalTheme.previewStorageKey)
            refresh()
        }
    #endif
}

// MARK: - 页面底色

/// 全 App 页面底色：节日开启时浅米白 / 深深松绿，关闭时原生分组背景。
///
/// 用 ViewModifier 而不是动态 UIColor：body 里读 `isActive` 才能让
/// SwiftUI 记住依赖，开关一拨就重绘。
private struct AppSeasonalPageBackground: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    private var seasonal: AppSeasonalState { .shared }

    func body(content: Content) -> some View {
        content.background(
            seasonal.isActive
                ? AppSeasonalToken.color(.appBackground, scheme: colorScheme)
                : Color(.systemGroupedBackground)
        )
    }
}

extension View {
    /// 页面级节日底色。原来的 `.background(Color(.systemGroupedBackground))` 直接换成它。
    func appSeasonalPageBackground() -> some View {
        modifier(AppSeasonalPageBackground())
    }
}
