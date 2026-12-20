import KeyboardCore
import UIKit

/// Immutable presentation input for the shared keyboard surface.
public struct KeyboardPreviewSnapshot: Equatable {
    public var layout: KeyboardLayoutStyle
    public var rowHeight: CGFloat
    public var interfaceStyle: UIUserInterfaceStyle
    public var candidateTier: Int
    public var keyStyle: CharacterKeyStyle
    public var shiftActive: Bool
    public var composition: String
    public var candidates: [String]
    public var paths: [String]
    /// 与键盘扩展的 `needsInputModeSwitchKey` 同一含义。默认关，地球键不占位。
    public var needsInputModeSwitchKey: Bool
    public var metrics: KeyboardKeyMetrics
    public var accessibilityLabel: String
    /// XMAS-SKIN-IMPL-177：预览是否渲染节日色（只影响允许的三处）。
    public var seasonalThemeEnabled: Bool

    public init(
        layout: KeyboardLayoutStyle,
        rowHeight: CGFloat,
        interfaceStyle: UIUserInterfaceStyle,
        candidateTier: Int,
        keyStyle: CharacterKeyStyle,
        shiftActive: Bool,
        composition: String,
        candidates: [String],
        paths: [String],
        metrics: KeyboardKeyMetrics,
        accessibilityLabel: String,
        needsInputModeSwitchKey: Bool = false,
        seasonalThemeEnabled: Bool = false
    ) {
        self.layout = layout
        self.rowHeight = rowHeight
        self.interfaceStyle = interfaceStyle
        self.candidateTier = candidateTier
        self.keyStyle = keyStyle
        self.shiftActive = shiftActive
        self.composition = composition
        self.candidates = candidates
        self.paths = paths
        self.needsInputModeSwitchKey = needsInputModeSwitchKey
        self.metrics = metrics
        self.accessibilityLabel = accessibilityLabel
        self.seasonalThemeEnabled = seasonalThemeEnabled
    }

    public static let sampleComposition = "ni hao"
    public static let sampleCandidates = ["你", "好", "你好"]
    public static let samplePaths = ["ni", "hao"]
    public static let accessibilityDescription = "预览键盘"
}
