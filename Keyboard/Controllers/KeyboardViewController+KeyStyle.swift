import KeyboardCore
import KeyboardPreviewUI
import UIKit

extension KeyboardViewController {
    var keyboardKeyMetrics: KeyboardKeyMetrics {
        KeyboardKeyMetrics(
            characterPointSize: characterKeyTitlePointSize,
            functionPointSize: functionKeyTitlePointSize,
            spacePointSize: spaceKeyTitlePointSize,
            symbolPointSize: functionKeySymbolPointSize,
            cornerRadius: keyCornerRadius,
            bold: characterKeyStyle.bold,
            rowHeight: keyHeight,
            horizontalSpacing: keyHorizontalSpacing,
            verticalSpacing: keySpacing,
            groupSpacing: keyboardGroupSpacing,
            // 与 `isExperimentalLiquidGlassMaterialEnabled` 同源：节日实色底不叠材质。
            liquidGlassEnabled: isExperimentalLiquidGlassMaterialEnabled
        )
    }

    var keyboardBackgroundColor: UIColor { KeyboardKeyStyler.keyboardBackgroundColor }
    var keyboardSurfaceHighlightColor: UIColor { KeyboardKeyStyler.keyboardSurfaceHighlightColor }
    var keyboardSurfaceFillColor: UIColor { KeyboardKeyStyler.keyboardSurfaceFillColor }
    var keyboardSurfaceMaterialTintColor: UIColor { KeyboardKeyStyler.keyboardSurfaceMaterialTintColor }

    var isExperimentalLiquidGlassMaterialEnabled: Bool {
        guard !UIAccessibility.isReduceTransparencyEnabled else { return false }
        // 节日皮肤要的是 v4 的实色底板；材质会把宿主 App 内容透上来，直接关掉。
        guard !KeyboardKeyStyler.seasonalContext.isEnabled else { return false }
        return cachedLiquidGlassMaterialEnabled
    }

    var characterKeyColor: UIColor { KeyboardKeyStyler.characterKeyColor }
    var functionKeyColor: UIColor { KeyboardKeyStyler.functionKeyColor }
    var highlightedKeyColor: UIColor { KeyboardKeyStyler.highlightedKeyColor }

    func applyIOS18DarkFunctionKeyEdgeIfNeeded(_ style: KeyVisualStyle, to button: UIButton) {
        KeyboardKeyStyler.applyIOS18DarkFunctionKeyEdgeIfNeeded(style, to: button, traits: traitCollection)
    }

    func applyKeyStyle(_ style: KeyVisualStyle, to button: UIButton) {
        KeyboardKeyStyler.apply(style, to: button, metrics: keyboardKeyMetrics, traits: traitCollection)
    }

    func keyStyle(for button: UIButton) -> KeyVisualStyle? {
        (button as? KeyboardKeyButton)?.visualStyle
    }

    func backgroundForStyle(_ style: KeyVisualStyle) -> UIColor {
        KeyboardKeyStyler.background(for: style)
    }

    /// 外观刷新时解析一次节日态并注入 `KeyboardKeyStyler`；之后每次按键取样式
    /// 只读这个缓存值，不再回读 App Group。主应用切换开关后，键盘在**下一次**
    /// 外观刷新（reload / 出现 / 布局）生效；不承诺同帧。
    private func refreshSeasonalKeyStyle() {
        let snapshot = makeSettingsSnapshot(sharedDefaults)
        // 窗口是唯一闸门；DEBUG 构建还会读预览开关（Release 恒为 false）。
        let enabled = SeasonalTheme.isActive(defaults: snapshot, at: Date())
        KeyboardKeyStyler.seasonalContext = .init(
            isEnabled: enabled,
            isNineKeyLayout: cachedLayoutStyle == .nineKey)
    }

    func applyKeyboardSurfaceStyle() {
        refreshSeasonalKeyStyle()
        KeyboardSurfaceChrome.apply(
            surface: keyboardSurfaceView,
            material: keyboardSurfaceMaterialView,
            fill: keyboardSurfaceFillView,
            highlight: keyboardSurfaceHighlightView,
            traits: traitCollection,
            liquidGlassEnabled: isExperimentalLiquidGlassMaterialEnabled
        )
        if let snowFallView = keyboardSurfaceView?.viewWithTag(98_241) as? KeyboardSnowFallView {
            keyboardSurfaceView.bringSubviewToFront(snowFallView)
            snowFallView.update(
                isSeasonalActive: KeyboardKeyStyler.seasonalContext.isEnabled,
                traits: traitCollection
            )
        }
        KeyboardSnowAccumulationController.shared.refreshTimerState()
    }
}
