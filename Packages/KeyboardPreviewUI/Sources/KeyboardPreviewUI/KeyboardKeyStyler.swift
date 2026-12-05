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
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 30 / 255, green: 30 / 255, blue: 32 / 255, alpha: 0.18)
                : UIColor(red: 209 / 255, green: 209 / 255, blue: 214 / 255, alpha: 0.10)
        }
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
        UIColor { traits in
            guard traits.userInterfaceStyle == .dark else {
                return UIColor(red: 235 / 255, green: 235 / 255, blue: 237 / 255, alpha: 1)
            }
            if #available(iOS 26.0, *) {
                return UIColor(red: 92 / 255, green: 92 / 255, blue: 96 / 255, alpha: 1)
            }
            return UIColor(red: 110 / 255, green: 110 / 255, blue: 114 / 255, alpha: 1)
        }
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
            button.backgroundColor = functionKeyColor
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
