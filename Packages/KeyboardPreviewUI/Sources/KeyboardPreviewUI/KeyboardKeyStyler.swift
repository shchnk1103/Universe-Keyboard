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

    /// 批二：节日「实色」钩子的唯一取色入口。
    ///
    /// 与批次一的叠色共用同一个开关缓存、同一条外观求值，以及同样的两条
    /// 辅助功能回退（降低透明度 / 增强对比），因此候选格与 Universe 入口
    /// 不需要、也不允许再读一次共享设置。关闭时返回 `nil`，调用方落回原生色。
    public static func seasonalSolidColor(
        _ accent: SeasonalTheme.Accent,
        traits: UITraitCollection
    ) -> UIColor? {
        seasonalAccent(accent, traits: traits)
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
            // 批三：节日开启时键盘底板走 v4 实色（浅 纸感米白 / 深 深松绿），
            // 关闭或无障碍回退时仍是原来的系统灰。
            if let holiday = seasonalSolidColor(.keyboardSurface, traits: traits) {
                return holiday
            }
            return traits.userInterfaceStyle == .dark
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
            // 批二：节日开启时字母键改用定稿实色（浅键帽白 / 深松针绿）。
            if let holidayFace = seasonalSolidColor(.letterKeyFace, traits: traits) {
                return holidayFace
            }
            guard traits.userInterfaceStyle == .dark else { return .white }
            if #available(iOS 26.0, *) {
                return UIColor(red: 62 / 255, green: 62 / 255, blue: 64 / 255, alpha: 1)
            }
            return UIColor(red: 86 / 255, green: 86 / 255, blue: 88 / 255, alpha: 1)
        }
    }

    /// 空格键键面。批二把 `.space` 从 `characterKeyColor` 中拆出：
    /// 节日开启时浅深两态都是星芒金；关闭时仍回到字母键的原生键帽色，
    /// 与拆分前完全一致。
    public static var spaceKeyColor: UIColor {
        UIColor { traits in
            if let holidayFace = seasonalSolidColor(.spaceKeyFace, traits: traits) {
                return holidayFace
            }
            return characterKeyColor.resolvedColor(with: traits)
        }
    }

    /// 字母键字色：节日开启时浅深松绿 / 深米白；关闭时 `label`。
    public static var characterKeyTitleColor: UIColor {
        UIColor { traits in
            seasonalSolidColor(.letterKeyText, traits: traits) ?? .label
        }
    }

    /// 空格键字色：节日开启时浅深两态都是深松绿；关闭时 `label`。
    public static var spaceKeyTitleColor: UIColor {
        UIColor { traits in
            seasonalSolidColor(.spaceKeyText, traits: traits) ?? .label
        }
    }

    /// 浅色态键帽 hairline：深松绿 25% 不透明度的物理 1px。
    ///
    /// 只给浅色态返回；深色态键帽与底板的亮度差本身够分辨，再加边会糊，
    /// 因此深色分支返回 `nil`，保留原来的分隔线描边。
    static func keycapHairline(traits: UITraitCollection) -> (width: CGFloat, color: UIColor)? {
        guard traits.userInterfaceStyle != .dark else { return nil }
        guard let color = seasonalSolidColor(.keycapHairline, traits: traits) else { return nil }
        let scale = max(traits.displayScale, 1)
        return (1 / scale, color.withAlphaComponent(SeasonalTheme.keycapHairlineOpacity))
    }

    public static var functionKeyColor: UIColor {
        UIColor { traits in
            // 批三：功能键（123 / 中 / 表情 / ⌫ / ^_^ / shift）浅 EDE7D8 / 深 26573F。
            if let holiday = seasonalSolidColor(.functionKeyFace, traits: traits) {
                return holiday
            }
            guard traits.userInterfaceStyle == .dark else {
                return UIColor(red: 174 / 255, green: 174 / 255, blue: 178 / 255, alpha: 1)
            }
            if #available(iOS 26.0, *) {
                return UIColor(red: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1)
            }
            return UIColor(red: 46 / 255, green: 46 / 255, blue: 48 / 255, alpha: 1)
        }
    }

    /// 功能键字色：节日开启时浅松针绿 / 深星芒金；关闭时 `label`。
    public static var functionKeyTitleColor: UIColor {
        UIColor { traits in
            seasonalSolidColor(.functionKeyText, traits: traits) ?? .label
        }
    }

    /// 回车键键面：节日开启时两布局、深浅统一为圣诞红；关闭时回落功能键色。
    public static var returnKeyColor: UIColor {
        UIColor { traits in
            seasonalSolidColor(.returnKeyFace, traits: traits)
                ?? functionKeyColor.resolvedColor(with: traits)
        }
    }

    /// 回车键字色：节日开启时红底纯白；关闭时 `label`。
    public static var returnKeyTitleColor: UIColor {
        UIColor { traits in
            seasonalSolidColor(.returnKeyText, traits: traits) ?? .label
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
        case .character:
            return characterKeyColor
        case .space:
            // 批二：空格独立分支。绝不能与字母键共用同一个 case，
            // 否则节日空格会被字母键规则覆盖。
            return spaceKeyColor
        case .function, .returnKey:
            // v4：回车是「执行」，两布局都要红；批一那处 12% 叠色只作用于九宫格，
            // 这里改成实色后 26 键与九宫格共用同一套颜色。
            return style == .returnKey ? returnKeyColor : functionKeyColor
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
        // 模板图标（⌫ / ⇧ / ☺ / ⏎ / 🌐）走的是 `tintColor`，不吃 `titleColor`。
        // 两处必须同时换，否则键面已经是节日色、图标还留在系统黑。
        button.tintColor = titleColor(for: style)

        switch style {
        case .character:
            button.backgroundColor = characterKeyColor
            // 字色随键面一起换；关闭主题时这两个动态色会自己落回 `label`。
            button.setTitleColor(characterKeyTitleColor, for: .normal)
            applyKeycapHairlineIfNeeded(to: button, traits: traits)
            button.titleLabel?.font = .systemFont(
                ofSize: metrics.characterPointSize, weight: metrics.bold ? .bold : .regular)
        case .function:
            button.backgroundColor = functionKeyColor
            button.setTitleColor(functionKeyTitleColor, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: metrics.functionPointSize, weight: .regular)
        case .space:
            button.backgroundColor = spaceKeyColor
            button.setTitleColor(spaceKeyTitleColor, for: .normal)
            applyKeycapHairlineIfNeeded(to: button, traits: traits)
            button.titleLabel?.font = .systemFont(ofSize: metrics.spacePointSize, weight: .regular)
        case .returnKey:
            button.backgroundColor = returnKeyColor
            button.setTitleColor(returnKeyTitleColor, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: metrics.functionPointSize, weight: .regular)
        case .active:
            if KeyboardKeyStyler.seasonalContext.isEnabled {
                let face = seasonalSolidColor(.selectedCandidateFace, traits: traits) ?? .label
                let text = seasonalSolidColor(.selectedCandidateText, traits: traits) ?? .systemBackground
                button.backgroundColor = face
                button.setTitleColor(text, for: .normal)
                button.tintColor = text
            } else {
                button.backgroundColor = .label
                button.setTitleColor(.systemBackground, for: .normal)
                button.tintColor = .systemBackground
            }
            button.titleLabel?.font = .systemFont(ofSize: metrics.functionPointSize, weight: .semibold)
        }
        if let keyButton = button as? KeyboardKeyButton {
            keyButton.updateSnowCap(now: CACurrentMediaTime())
        }
    }

    /// 每种键面「该用什么字色」的单一出处。
    ///
    /// 文字标题与模板图标共用它：调用方（键工厂、行构建、状态刷新）
    /// 需要在样式应用之后重设 tint 时，也必须从这里取，不能写死 `.label`。
    public static func titleColor(for style: KeyVisualStyle) -> UIColor {
        switch style {
        case .character: return characterKeyTitleColor
        case .space: return spaceKeyTitleColor
        case .function: return functionKeyTitleColor
        case .returnKey: return returnKeyTitleColor
        case .active: return .systemBackground
        }
    }

    /// 浅色节日态键帽加一条物理 1px hairline。
    ///
    /// 不在节日浅色态时什么都不做：调用点已先写好原来的分隔线描边，
    /// 深色态因此保持零条 hairline。
    private static func applyKeycapHairlineIfNeeded(
        to button: UIButton, traits: UITraitCollection
    ) {
        guard let hairline = keycapHairline(traits: traits) else { return }
        button.layer.borderWidth = hairline.width
        button.layer.borderColor = hairline.color.cgColor
    }

    public static func materialEffect(traits: UITraitCollection, liquidGlassEnabled: Bool) -> UIVisualEffect? {
        // 节日实色底不允许叠材质：材质会把下面的 App 内容透上来，米白/深松绿就脏了。
        guard !KeyboardKeyStyler.seasonalContext.isEnabled else { return nil }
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
            // Scheme A: keep the extension surface transparent so it blends seamlessly
            // with the system keyboard sheet and bottom globe/dictation chrome.
            fill.backgroundColor = .clear
        }
        highlight.backgroundColor = .clear
        highlight.isHidden = true
        highlight.isUserInteractionEnabled = false
    }
}
