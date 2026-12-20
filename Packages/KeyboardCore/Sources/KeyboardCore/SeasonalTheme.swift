import CoreFoundation
import Foundation

/// XMAS-SKIN-IMPL-177：圣诞节日主题的共用判定与调色板。
///
/// 这一份是**唯一**的时间窗口与颜色来源：主应用、键盘扩展和预览都从这里取值，
/// 不允许任何一侧再写第二份窗口判断或手写十六进制。
///
/// 语义（与设计定稿的真值表一致）：
///
/// | 存储值 | 北京时间 12-20 00:00:00...12-26 23:59:59 | 窗口外 |
/// |---|---|---|
/// | 无 | 开 | 关 |
/// | false | 关 | 关 |
/// | true | 开 | 开 |
///
/// 窗口只做求值，**绝不写存储**：写入只发生在用户手动拨动开关时。
public enum SeasonalTheme {
    /// App Group UserDefaults 的键名。缺失或类型不符都按「没有用户选择」处理。
    public static let storageKey = "seasonalTheme.enabled"

    /// 窗口按北京时间计算，与设备时区无关。
    public static let windowTimeZone = TimeZone(identifier: "Asia/Shanghai")!

    /// 节日窗口：每年 12-20 00:00:00（含）到 12-26 23:59:59（含）。
    /// 只按「月-日」判断，不写死年份。
    public static func isInWindow(
        _ date: Date,
        timeZone: TimeZone = SeasonalTheme.windowTimeZone
    ) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day], from: date)
        guard let month = parts.month, let day = parts.day else { return false }
        return month == 12 && (20...26).contains(day)
    }

    /// 用户的选择。没有值（或类型不符）= `unset`，不是「关」。
    public enum Choice: Equatable, Sendable {
        case unset
        case off
        case on
    }

    /// 把存储值解成三态。只接受真正的布尔；Int/String 一律当作类型不符。
    public static func choice(from value: Any?) -> Choice {
        guard let number = value as? NSNumber else { return .unset }
        // Swift 里 Int 也会桥成 NSNumber；用 CFBoolean 的 type id 排除它们。
        guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return .unset }
        return number.boolValue ? .on : .off
    }

    /// 从快照读取三态（键盘侧的外观快照）。
    public static func choice(from defaults: SettingsSnapshot?) -> Choice {
        choice(from: defaults?.object(forKey: storageKey))
    }

    /// 从 `UserDefaults` 读取三态（主应用侧）。
    public static func choice(from defaults: UserDefaults?) -> Choice {
        choice(from: defaults?.object(forKey: storageKey))
    }

    /// 求值：用户选择优先于窗口；`unset` 才看窗口。
    public static func isEnabled(stored: Choice, at date: Date) -> Bool {
        switch stored {
        case .on:
            return true
        case .off:
            return false
        case .unset:
            return isInWindow(date)
        }
    }

    /// 便捷入口：直接从快照求值。
    public static func isEnabled(defaults: SettingsSnapshot?, at date: Date) -> Bool {
        isEnabled(stored: choice(from: defaults), at: date)
    }

    // MARK: - 调色板

    /// 8 位 sRGB。用整数定义，避免手写浮点误差。
    public struct RGB8: Equatable, Sendable {
        public let red: Int
        public let green: Int
        public let blue: Int

        public init(red: Int, green: Int, blue: Int) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        /// 0...1 的分量，供 UIKit/SwiftUI 转换。
        public var redUnit: Double { Double(red) / 255 }
        public var greenUnit: Double { Double(green) / 255 }
        public var blueUnit: Double { Double(blue) / 255 }
    }

    public enum Appearance: Sendable {
        case light
        case dark
    }

    /// 设计定稿色值来源。`.red` / `.green` 属于主应用装饰，键盘侧只用本批新增的三个 case。
    public enum Accent: Sendable {
        case red
        case green
        /// 键盘底板。
        case keyboardSurface
        /// 按压态高亮。
        case pressedHighlight
        /// 中文九宫格宽回车键板。
        case returnPlate

        // MARK: 批二（XMAS-SKIN-HOOKS-181）的实色钩子
        // 只补颜色，不改任何布局或交互；调用点一律经这些 case 取色。

        /// 字母键未按压态键面。
        case letterKeyFace
        /// 字母键字色。
        case letterKeyText
        /// 空格键键面（浅深同值）。
        case spaceKeyFace
        /// 空格键字色（浅深同值）。
        case spaceKeyText
        /// 选中候选块的底色。
        case selectedCandidateFace
        /// 选中候选的字色。
        case selectedCandidateText
        /// 候选为空时 Universe 入口的着色。
        case universeEntry
        /// 主 App 首页底色。
        case appBackground
        /// 浅色态键帽 hairline 描边色（深色态不使用）。
        case keycapHairline

        public func rgb(for appearance: Appearance) -> RGB8 {
            switch (self, appearance) {
            case (.red, .light): return SeasonalTheme.lightRed
            case (.red, .dark): return SeasonalTheme.darkRed
            case (.green, .light): return SeasonalTheme.lightGreen
            case (.green, .dark): return SeasonalTheme.darkGreen
            case (.keyboardSurface, .light): return SeasonalTheme.lightKeyboardSurface
            case (.keyboardSurface, .dark): return SeasonalTheme.darkKeyboardSurface
            case (.pressedHighlight, .light): return SeasonalTheme.lightPressedHighlight
            case (.pressedHighlight, .dark): return SeasonalTheme.darkPressedHighlight
            case (.returnPlate, .light): return SeasonalTheme.returnPlate
            case (.returnPlate, .dark): return SeasonalTheme.returnPlate
            // 批二实色：字母键
            case (.letterKeyFace, .light): return SeasonalTheme.keycapWhite
            case (.letterKeyFace, .dark): return SeasonalTheme.pine
            case (.letterKeyText, .light): return SeasonalTheme.deepPine
            case (.letterKeyText, .dark): return SeasonalTheme.cream
            // 批二实色：空格键（浅深同值）
            case (.spaceKeyFace, .light), (.spaceKeyFace, .dark): return SeasonalTheme.starGold
            case (.spaceKeyText, .light), (.spaceKeyText, .dark): return SeasonalTheme.deepPine
            // 批二实色：选中候选
            case (.selectedCandidateFace, .light): return SeasonalTheme.deepPine
            case (.selectedCandidateFace, .dark): return SeasonalTheme.starGold
            case (.selectedCandidateText, .light): return SeasonalTheme.keycapWhite
            case (.selectedCandidateText, .dark): return SeasonalTheme.deepPine
            // 批二实色：Universe 入口
            case (.universeEntry, .light): return SeasonalTheme.pine
            case (.universeEntry, .dark): return SeasonalTheme.starGold
            // 批二实色：主 App 底色
            case (.appBackground, .light): return SeasonalTheme.cream
            case (.appBackground, .dark): return SeasonalTheme.deepPine
            // 浅色态键帽描边；深色态分支配不到它（调用方只走浅色分支）
            case (.keycapHairline, .light), (.keycapHairline, .dark): return SeasonalTheme.deepPine
            }
        }
    }

    public static let lightRed = RGB8(red: 0xC4, green: 0x3B, blue: 0x2E)
    public static let darkRed = RGB8(red: 0xFF, green: 0x6B, blue: 0x5E)
    public static let lightGreen = RGB8(red: 0x1E, green: 0x6E, blue: 0x4B)
    public static let darkGreen = RGB8(red: 0x4C, green: 0xC3, blue: 0x8A)

    /// 键盘底板：浅 `#F2EEE4` / 深 `#1E4B37`。
    public static let lightKeyboardSurface = RGB8(red: 0xF2, green: 0xEE, blue: 0xE4)
    public static let darkKeyboardSurface = RGB8(red: 0x1E, green: 0x4B, blue: 0x37)
    /// 按压高亮：浅 `#E4DBC8` / 深 `#24573F`。
    public static let lightPressedHighlight = RGB8(red: 0xE4, green: 0xDB, blue: 0xC8)
    public static let darkPressedHighlight = RGB8(red: 0x24, green: 0x57, blue: 0x3F)
    /// 九宫格宽回车板：`#C8463C`，浅深同值。
    public static let returnPlate = RGB8(red: 0xC8, green: 0x46, blue: 0x3C)

    // MARK: - 批二定稿基础色（十六进制全批只在这一段出现一次）

    /// 键帽白 `#FBF7EC`。
    public static let keycapWhite = RGB8(red: 0xFB, green: 0xF7, blue: 0xEC)
    /// 深松绿 `#1E4B37`。
    public static let deepPine = RGB8(red: 0x1E, green: 0x4B, blue: 0x37)
    /// 松针绿 `#2E6B4F`。
    public static let pine = RGB8(red: 0x2E, green: 0x6B, blue: 0x4F)
    /// 星芒金 `#F2CE85`。
    public static let starGold = RGB8(red: 0xF2, green: 0xCE, blue: 0x85)
    /// 纸感米白 `#F2EEE4`。
    public static let cream = RGB8(red: 0xF2, green: 0xEE, blue: 0xE4)

    /// 浅色态键帽 hairline 的不透明度；只用于浅色态的物理 1px 描边。
    public static let keycapHairlineOpacity = 0.25

    /// 浓度上限（是上限，不是目标）。
    public enum Budget {
        /// 键盘底板叠色。
        public static let keyboardSurface = 0.06
        /// 按压态高亮叠色。
        public static let pressedHighlight = 0.06
        /// 中文九宫格宽回车键板。
        public static let nineKeyReturnPlate = 0.12
        /// 主应用装饰填充。
        public static let appDecoration = 0.12
    }
}
