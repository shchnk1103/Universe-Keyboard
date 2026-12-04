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
            liquidGlassEnabled: cachedLiquidGlassMaterialEnabled && !UIAccessibility.isReduceTransparencyEnabled
        )
    }

    var keyboardBackgroundColor: UIColor { KeyboardKeyStyler.keyboardBackgroundColor }
    var keyboardSurfaceHighlightColor: UIColor { KeyboardKeyStyler.keyboardSurfaceHighlightColor }
    var keyboardSurfaceFillColor: UIColor { KeyboardKeyStyler.keyboardSurfaceFillColor }
    var keyboardSurfaceMaterialTintColor: UIColor { KeyboardKeyStyler.keyboardSurfaceMaterialTintColor }

    var isExperimentalLiquidGlassMaterialEnabled: Bool {
        guard !UIAccessibility.isReduceTransparencyEnabled else { return false }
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

    func applyKeyboardSurfaceStyle() {
        KeyboardSurfaceChrome.apply(
            surface: keyboardSurfaceView,
            material: keyboardSurfaceMaterialView,
            fill: keyboardSurfaceFillView,
            highlight: keyboardSurfaceHighlightView,
            traits: traitCollection,
            liquidGlassEnabled: isExperimentalLiquidGlassMaterialEnabled
        )
    }
}
