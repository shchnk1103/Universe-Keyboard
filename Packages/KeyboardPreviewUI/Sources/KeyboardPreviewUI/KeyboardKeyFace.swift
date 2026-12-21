import KeyboardCore
import UIKit

/// What a key face *is*: title, key-face style, symbol, scale floor and spoken text.
/// Callers own how the button is wired (targets, accessibility identity, gestures),
/// so the extension produces an acting key and the settings preview a still one from
/// the same description.
public struct KeyboardKeyFace: Equatable {
    /// The identity the caller uses for lookups. `KeyboardKeyFaceApplier` never writes
    /// it: the extension has its own identity rules (nine-key digit payload).
    public var identifier: String
    public var title: String
    /// Non-nil means the title follows `CharacterKeyStyle` case rules.
    public var layout: CharacterKeyStyle.Layout?
    public var style: KeyVisualStyle
    /// SF Symbol name; when present the face is drawn as a template image.
    public var systemSymbol: String?
    public var minimumScaleFactor: CGFloat?
    /// Overrides the style's point size when present.
    public var fontPointSize: CGFloat?
    /// Re-applies the style's point size with a different weight when present.
    public var fontWeight: UIFont.Weight?
    public var accessibilityLabel: String?
    public var accessibilityHint: String?

    public init(
        identifier: String,
        title: String,
        layout: CharacterKeyStyle.Layout? = nil,
        style: KeyVisualStyle,
        systemSymbol: String? = nil,
        minimumScaleFactor: CGFloat? = nil,
        fontPointSize: CGFloat? = nil,
        fontWeight: UIFont.Weight? = nil,
        accessibilityLabel: String? = nil,
        accessibilityHint: String? = nil
    ) {
        self.identifier = identifier
        self.title = title
        self.layout = layout
        self.style = style
        self.systemSymbol = systemSymbol
        self.minimumScaleFactor = minimumScaleFactor
        self.fontPointSize = fontPointSize
        self.fontWeight = fontWeight
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityHint = accessibilityHint
    }
}

/// The single description of the keys the extension and the settings preview both draw:
/// nine-key grid, nine-key right column, nine-key bottom row, and the 26-key rows.
/// Titles that depend on runtime state (中输入/英、123/ABC、空格/space、⇧) are passed in.
@MainActor
extension KeyboardKeyFace {
    // MARK: 九键网格左侧四列

    public static let numbersPage = KeyboardKeyFace(
        identifier: "123", title: "123", style: .function)
    public static let symbolsPage = KeyboardKeyFace(
        identifier: "#+=", title: "#+=", style: .function)
    public static let punctuation = KeyboardKeyFace(
        identifier: T9CommonPunctuationChrome.keyTitle,
        title: T9CommonPunctuationChrome.keyTitle,
        style: .character,
        minimumScaleFactor: 0.55,
        accessibilityLabel: T9CommonPunctuationChrome.accessibilityLabel)

    /// `[ABC] [DEF] … [WXYZ]`：字母组是字符键，RIME 载荷仍是数字（ADR 0018）。
    public static func t9Letters(_ letters: String, digit: String) -> KeyboardKeyFace {
        KeyboardKeyFace(
            identifier: digit,
            title: letters.isEmpty ? digit : letters,
            layout: letters.isEmpty ? nil : .chinese9,
            style: .character,
            minimumScaleFactor: 0.7,
            accessibilityLabel: letters.isEmpty ? "数字 \(digit)" : "\(letters)，数字 \(digit)")
    }

    // MARK: 九键右列

    public static let delete = KeyboardKeyFace(
        identifier: "delete", title: "", style: .function, systemSymbol: "delete.left")
    /// 生产九键右列中间是文本颜表情键 `^_^`，不是 emoji 笑脸符号。
    public static let kaomoji = KeyboardKeyFace(
        identifier: "kaomoji",
        title: KaomojiChrome.keyTitle,
        style: .function,
        minimumScaleFactor: 0.55,
        fontWeight: .medium,
        accessibilityLabel: KaomojiChrome.accessibilityLabel,
        accessibilityHint: KaomojiChrome.accessibilityHint)
    public static let returnKey = KeyboardKeyFace(
        identifier: "return", title: "", style: .returnKey, systemSymbol: "return")

    // MARK: 底行

    public static let globe = KeyboardKeyFace(
        identifier: "globe", title: "", style: .function, systemSymbol: "globe")
    public static let emojiSwitch = KeyboardKeyFace(
        identifier: "emoji",
        title: "",
        style: .function,
        systemSymbol: "face.smiling",
        accessibilityLabel: "表情键盘",
        accessibilityHint: "切换到表情键盘。")
    public static let selectPinyin = KeyboardKeyFace(
        identifier: "select-pinyin",
        title: "选拼音",
        style: .function,
        minimumScaleFactor: 0.45,
        accessibilityLabel: "选拼音",
        accessibilityHint: "选择拼音")
    public static func space(_ title: String) -> KeyboardKeyFace {
        KeyboardKeyFace(identifier: "space", title: title, style: .space)
    }
    public static func inputMode(_ title: String) -> KeyboardKeyFace {
        KeyboardKeyFace(identifier: "mode", title: title, style: .function)
    }
    public static func pageSwitch(_ title: String) -> KeyboardKeyFace {
        KeyboardKeyFace(identifier: "page", title: title, style: .function)
    }
    /// 数字/符号页底行「回到字母页」键（拼音 / English / ABC）。
    public static func lettersPage(_ title: String) -> KeyboardKeyFace {
        KeyboardKeyFace(
            identifier: "letters-page", title: title, style: .function, minimumScaleFactor: 0.65)
    }

    // MARK: 26 键

    /// 26-key Shift / Caps Lock face. Default outline `shift` matches `.off`;
    /// the live keyboard refreshes fill variants in `updateShiftButtonAppearance`.
    public static let shift = KeyboardKeyFace(
        identifier: "shift", title: "", style: .function, systemSymbol: "shift")
    /// 26 键字符页的布局规则：中文跟 `.chinese26`，英文跟 `.english26`。
    public static func letterLayout(chinese: Bool) -> CharacterKeyStyle.Layout {
        chinese ? .chinese26 : .english26
    }
    /// 26 键字符键。`layout` 决定跟随中文/英文大小写规则。
    public static func letter(_ key: String, layout: CharacterKeyStyle.Layout) -> KeyboardKeyFace {
        KeyboardKeyFace(
            identifier: key, title: key, layout: layout, style: .character, minimumScaleFactor: 0.7)
    }
}

/// Turns a `KeyboardKeyFace` into a styled button. Wiring stays with the caller.
@MainActor
public enum KeyboardKeyFaceApplier {
    /// 接受 `UIButton`：扩展的键工厂返回 `UIButton`，设置预览返回 `KeyboardKeyButton`，
    /// 两者同一份键面描述。（`KeyboardKeyStyler` 也写在 `UIButton` 上。）
    public static func apply(
        _ face: KeyboardKeyFace,
        to button: UIButton,
        metrics: KeyboardKeyMetrics,
        traits: UITraitCollection,
        keyStyle: CharacterKeyStyle,
        shifted: Bool
    ) {
        // 记住最后一次应用的键面：字号/字重就地刷新时不必重建按钮。
        (button as? KeyboardKeyButton)?.appliedKeyFace = face
        // 样式在前：字号与颜色由 style 决定，face 只描述例外（权重、缩放下限）。
        KeyboardKeyStyler.apply(face.style, to: button, metrics: metrics, traits: traits)
        if KeyboardKeyStyler.seasonalContext.isEnabled, face.style == .space {
            button.setTitle(nil, for: .normal)
            button.setAttributedTitle(nil, for: .normal)
            button.setPreferredSymbolConfiguration(nil, forImageIn: .normal)
            button.setImage(KeyboardSeasonalMotifs.christmasTreeImage(), for: .normal)
        } else if KeyboardKeyStyler.seasonalContext.isEnabled, face.style == .returnKey {
            button.setTitle(nil, for: .normal)
            button.setAttributedTitle(nil, for: .normal)
            button.setPreferredSymbolConfiguration(nil, forImageIn: .normal)
            button.setImage(KeyboardSeasonalMotifs.returnBellImage(), for: .normal)
            KeyboardSeasonalAnimations.activeReturnButton = button
        } else if KeyboardKeyStyler.seasonalContext.isEnabled,
            face.identifier == "delete" || face.systemSymbol == "delete.left"
        {
            button.setTitle(nil, for: .normal)
            button.setAttributedTitle(nil, for: .normal)
            button.setPreferredSymbolConfiguration(nil, forImageIn: .normal)
            button.setImage(KeyboardSeasonalMotifs.candyCaneImage(), for: .normal)
        } else if let symbol = face.systemSymbol {
            KeyboardKeyFaceFactory.applyFunctionSymbol(
                symbol, to: button, pointSize: metrics.symbolPointSize)
        } else {
            // Recycled chrome keys may still carry an SF Symbol; clear it before
            // drawing a title-based face so Shift→letter reuse stays clean.
            button.setImage(nil, for: .normal)
            button.setPreferredSymbolConfiguration(nil, forImageIn: .normal)
            let title =
                face.layout.map {
                    keyStyle.displayTitle(face.title, layout: $0, shifted: shifted)
                } ?? face.title
            button.setTitle(title, for: .normal)
            button.titleLabel?.numberOfLines = 1
            if let scale = face.minimumScaleFactor {
                button.titleLabel?.adjustsFontSizeToFitWidth = true
                button.titleLabel?.minimumScaleFactor = scale
            }
        }
        if face.fontPointSize != nil || face.fontWeight != nil {
            let pointSize = face.fontPointSize ?? button.titleLabel?.font.pointSize ?? metrics.functionPointSize
            button.titleLabel?.font = .systemFont(
                ofSize: pointSize, weight: face.fontWeight ?? .regular)
        }
        if let label = face.accessibilityLabel {
            button.accessibilityLabel = label
        }
        if let hint = face.accessibilityHint {
            button.accessibilityHint = hint
        }
    }
}
