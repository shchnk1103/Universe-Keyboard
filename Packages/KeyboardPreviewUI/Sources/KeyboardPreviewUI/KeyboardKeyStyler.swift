import KeyboardCore
import UIKit

/// Key-face and tray colors extracted from `KeyboardViewController+KeyStyle`.
/// Production and the settings preview both call this type.
///
/// The `apply` helpers mutate `UIButton`/`UIView` state, so the type itself is
/// main-actor isolated for the same reason as `KeyboardKeyFaceFactory`: the
/// Swift 5 language-mode package does not inherit a default actor isolation
/// from the app target under the Xcode 26.6 CI toolchain.
@MainActor
public enum KeyboardKeyStyler {
    /// 当前渲染上下文的节日主题态。由外观刷新（键盘）或快照（预览）注入，
    /// 默认关；颜色解析本身只读这个值，不再回读 UserDefaults。
    ///
    /// 只允许三处出现节日色：键盘底板、按压高亮、九宫格回车键板。
    public struct SeasonalContext: Equatable, Sendable {
        public var isEnabled: Bool
        public var isNineKeyLayout: Bool

        public init(isEnabled: Bool, isNineKeyLayout: Bool) {
            self.isEnabled = isEnabled
            self.isNineKeyLayout = isNineKeyLayout
        }

        public static let disabled = SeasonalContext(isEnabled: false, isNineKeyLayout: false)
    }

    public static var seasonalContext: SeasonalContext = .disabled

    /// 节日色只叠在原生解析色上，不写死浅/深底色。
    /// 「降低透明度」退回原生；「增强对比」全部消失；两种都只会提高对比度。
    private static func seasonalAccent(
        _ accent: SeasonalTheme.Accent,
        traits: UITraitCollection
    ) -> UIColor? {
        guard seasonalContext.isEnabled else { return nil }
        guard !UIAccessibility.isReduceTransparencyEnabled else { return nil }
        guard !UIAccessibility.isDarkerSystemColorsEnabled else { return nil }
        let appearance: SeasonalTheme.Appearance = traits.userInterfaceStyle == .dark ? .dark : .light
        let rgb = accent.rgb(for: appearance)
        return UIColor(red: rgb.redUnit, green: rgb.greenUnit, blue: rgb.blueUnit, alpha: 1)
    }

    /// 把节日色按 `fraction`（≤ 预算）叠到 `base` 的解析结果上，保留 base 的 alpha。
    static func tinted(_ base: UIColor, accent: SeasonalTheme.Accent, fraction: CGFloat) -> UIColor {
        guard seasonalContext.isEnabled else { return base }
        return UIColor { traits in
            let resolved = base.resolvedColor(with: traits)
            guard let tint = seasonalAccent(accent, traits: traits) else { return resolved }
            var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
            var tr: CGFloat = 0, tg: CGFloat = 0, tb: CGFloat = 0, ta: CGFloat = 0
            guard resolved.getRed(&br, green: &bg, blue: &bb, alpha: &ba),
                tint.getRed(&tr, green: &tg, blue: &tb, alpha: &ta)
            else { return resolved }
            let f = min(max(fraction, 0), 1)
            // alpha 沿用 base 的 `ba`：底板本身是半透明蒙层，填满会盖掉下面的材质。
            return UIColor(
                red: br * (1 - f) + tr * f,
                green: bg * (1 - f) + tg * f,
                blue: bb * (1 - f) + tb * f,
                alpha: ba)
        }
    }
    public static var keyboardBackgroundColor: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 30 / 255, green: 30 / 255, blue: 32 / 255, alpha: 1)
                : UIColor(red: 209 / 255, green: 209 / 255, blue: 214 / 255, alpha: 1)
        }
    }

    public static var keyboardSurfaceHighlightColor: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.035)
                : UIColor.white.withAlphaComponent(0.08)
        }
    }

    public static var keyboardSurfaceFillColor: UIColor {
        tinted(
            UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 30 / 255, green: 30 / 255, blue: 32 / 255, alpha: 0.18)
                    : UIColor(red: 209 / 255, green: 209 / 255, blue: 214 / 255, alpha: 0.10)
            },
            accent: .keyboardSurface,
            fraction: SeasonalTheme.Budget.keyboardSurface)
    }

    public static var keyboardSurfaceMaterialTintColor: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 30 / 255, green: 30 / 255, blue: 32 / 255, alpha: 0.10)
                : UIColor(red: 209 / 255, green: 209 / 255, blue: 214 / 255, alpha: 0.06)
        }
    }

    public static var characterKeyColor: UIColor {
        UIColor { traits in
            guard traits.userInterfaceStyle == .dark else { return .white }
            if #available(iOS 26.0, *) {
                return UIColor(red: 62 / 255, green: 62 / 255, blue: 64 / 255, alpha: 1)
            }
            return UIColor(red: 86 / 255, green: 86 / 255, blue: 88 / 255, alpha: 1)
        }
    }

    public static var functionKeyColor: UIColor {
        UIColor { traits in
            guard traits.userInterfaceStyle == .dark else {
                return UIColor(red: 174 / 255, green: 174 / 255, blue: 178 / 255, alpha: 1)
            }
            if #available(iOS 26.0, *) {
                return UIColor(red: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1)
            }
            return UIColor(red: 46 / 255, green: 46 / 255, blue: 48 / 255, alpha: 1)
        }
    }

    public static var highlightedKeyColor: UIColor {
        tinted(
            UIColor { traits in
                guard traits.userInterfaceStyle == .dark else {
                    return UIColor(red: 235 / 255, green: 235 / 255, blue: 237 / 255, alpha: 1)
                }
                if #available(iOS 26.0, *) {
                    return UIColor(red: 92 / 255, green: 92 / 255, blue: 96 / 255, alpha: 1)
                }
                return UIColor(red: 110 / 255, green: 110 / 255, blue: 114 / 255, alpha: 1)
            },
            accent: .pressedHighlight,
            fraction: SeasonalTheme.Budget.pressedHighlight)
    }

    public static func background(for style: KeyVisualStyle) -> UIColor {
        switch style {
        case .character, .space:
            return characterKeyColor
        case .function, .returnKey:
            return functionKeyColor
        case .active:
            return .label
        }
    }

    public static func applyIOS18DarkFunctionKeyEdgeIfNeeded(
        _ style: KeyVisualStyle, to button: UIButton, traits: UITraitCollection
    ) {
        guard style == .function || style == .returnKey else { return }
        guard traits.userInterfaceStyle == .dark else { return }
        if #available(iOS 26.0, *) { return }
        button.layer.borderWidth = 0.5
        button.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
    }

    public static func apply(
        _ style: KeyVisualStyle, to button: UIButton, metrics: KeyboardKeyMetrics, traits: UITraitCollection
    ) {
        (button as? KeyboardKeyButton)?.visualStyle = style
        button.layer.cornerRadius = metrics.cornerRadius
        button.layer.cornerCurve = .continuous
        button.layer.masksToBounds = false
        button.layer.borderWidth = 0.33
        button.layer.borderColor = UIColor.separator.withAlphaComponent(0.3).cgColor
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = (style == .character || style == .space) ? 0.18 : 0
        button.layer.shadowRadius = 0
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        applyIOS18DarkFunctionKeyEdgeIfNeeded(style, to: button, traits: traits)
        button.setTitleColor(.label, for: .normal)
        button.tintColor = .label

        switch style {
        case .character:
            button.backgroundColor = characterKeyColor
            button.titleLabel?.font = .systemFont(
                ofSize: metrics.characterPointSize, weight: metrics.bold ? .bold : .regular)
        case .function:
            button.backgroundColor = functionKeyColor
            button.titleLabel?.font = .systemFont(ofSize: metrics.functionPointSize, weight: .regular)
        case .space:
            button.backgroundColor = characterKeyColor
            button.titleLabel?.font = .systemFont(ofSize: metrics.spacePointSize, weight: .regular)
        case .returnKey:
            // 只有中文九宫格宽回车键板允许 12% 节日色；26 键回车板保持原生。
            if seasonalContext.isEnabled, seasonalContext.isNineKeyLayout {
                button.backgroundColor = Self.tinted(
                    functionKeyColor,
                    accent: .returnPlate,
                    fraction: SeasonalTheme.Budget.nineKeyReturnPlate)
            } else {
                button.backgroundColor = functionKeyColor
            }
            button.titleLabel?.font = .systemFont(ofSize: metrics.functionPointSize, weight: .regular)
        case .active:
            button.backgroundColor = .label
            button.setTitleColor(.systemBackground, for: .normal)
            button.tintColor = .systemBackground
            button.titleLabel?.font = .systemFont(ofSize: metrics.functionPointSize, weight: .semibold)
        }
    }

    public static func materialEffect(traits: UITraitCollection, liquidGlassEnabled: Bool) -> UIVisualEffect? {
        guard liquidGlassEnabled, !UIAccessibility.isReduceTransparencyEnabled else { return nil }
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect(style: .regular)
            effect.tintColor = keyboardSurfaceMaterialTintColor
            return effect
        }
        let style: UIBlurEffect.Style =
            traits.userInterfaceStyle == .dark
            ? .systemUltraThinMaterialDark
            : .systemUltraThinMaterialLight
        return UIBlurEffect(style: style)
    }
}

@MainActor
public enum KeyboardSurfaceChrome {
    public static func apply(
        surface: UIView,
        material: UIVisualEffectView,
        fill: UIView,
        highlight: UIView,
        traits: UITraitCollection,
        liquidGlassEnabled: Bool
    ) {
        surface.backgroundColor = .clear
        surface.layer.cornerRadius = 0
        surface.layer.cornerCurve = .continuous
        surface.layer.borderWidth = 0
        surface.layer.borderColor = nil
        surface.layer.masksToBounds = false

        material.isUserInteractionEnabled = false
        fill.isUserInteractionEnabled = false
        if let effect = KeyboardKeyStyler.materialEffect(traits: traits, liquidGlassEnabled: liquidGlassEnabled) {
            material.effect = effect
            material.isHidden = false
            fill.backgroundColor = KeyboardKeyStyler.keyboardSurfaceMaterialTintColor
        } else {
            material.effect = nil
            material.isHidden = true
            fill.backgroundColor = .clear
        }
        highlight.backgroundColor = .clear
        highlight.isHidden = true
        highlight.isUserInteractionEnabled = false
    }
}
