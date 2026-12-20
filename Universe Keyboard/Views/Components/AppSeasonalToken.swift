import KeyboardCore
import SwiftUI

/// XMAS-SKIN-IMPL-177：主应用的节日色入口。
///
/// 数值只在 `KeyboardCore.SeasonalTheme` 里定义一次；这里只做 SwiftUI 转换，
/// 调用点不得再出现十六进制。颜色只用于填充、描边和图标，不染任何文字。
enum AppSeasonalToken {
    static func color(_ accent: SeasonalTheme.Accent, scheme: ColorScheme) -> Color {
        color(accent.rgb(for: scheme == .dark ? .dark : .light))
    }

    static func color(_ rgb: SeasonalTheme.RGB8) -> Color {
        Color(
            .sRGB,
            red: rgb.redUnit, green: rgb.greenUnit, blue: rgb.blueUnit,
            opacity: 1)
    }

    /// 装饰用的节日红（首页火焰）。
    static func accent(scheme: ColorScheme) -> Color {
        color(.red, scheme: scheme)
    }

    /// 装饰用的节日绿（角落雪花）。
    static func decoration(scheme: ColorScheme) -> Color {
        color(.green, scheme: scheme)
    }
}

/// 主应用侧的开关求值：窗口只读，不写存储。
enum AppSeasonalPreference {
    static var defaults: UserDefaults? {
        UserDefaults(suiteName: universeAppGroupID)
    }

    /// 当前是否应显示节日色（用户手动选择优先于窗口）。
    static func isActive(at date: Date = .now) -> Bool {
        SeasonalTheme.isEnabled(stored: SeasonalTheme.choice(from: defaults), at: date)
    }

    /// 浮动开关只保存显式布尔；窗口本身从不写存储。
    static func store(_ enabled: Bool) {
        defaults?.set(enabled, forKey: SeasonalTheme.storageKey)
    }
}
