import UIKit

/// Visual key construction shared by the live keyboard and the settings preview.
/// Targets, gestures, and input actions stay with the caller.
///
/// `UIButton` construction and mutation are main-actor isolated. The annotation
/// is explicit rather than relying on `SWIFT_DEFAULT_ACTOR_ISOLATION`, which
/// the Xcode 26.6 CI toolchain does not apply to this Swift 5 language-mode
/// package; without it every UIKit call here is a Swift 6 isolation error.
@MainActor
public enum KeyboardKeyFaceFactory {
    public static let shuangpinSublegendTag = 0x5350_4C47

    public static func makeButton(title: String, characterPointSize: CGFloat, bold: Bool) -> KeyboardKeyButton {
        let button = KeyboardKeyButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: characterPointSize, weight: bold ? .bold : .regular)
        // 行高由行约束决定，键帽内容不得反过来要求更多高度。22pt 符号、大字号粗体
        // 字的按钮固有高度都不该把整行撑高；垂直方向的抗压缩优先级降到 hugging 同档，
        // 让 `.defaultHigh` 的行高约束真正生效（横向仍保留默认值，列宽照旧由列约束决定）。
        button.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return button
    }

    public static func configureInsertKeyTitle(_ button: UIButton, identifier: String) {
        button.accessibilityIdentifier = identifier
        button.titleLabel?.numberOfLines = 1
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.7
    }

    public static func applyFunctionSymbol(_ systemName: String, to button: UIButton, pointSize: CGFloat) {
        button.setTitle(nil, for: .normal)
        button.setAttributedTitle(nil, for: .normal)
        let image = UIImage(systemName: systemName)?.withRenderingMode(.alwaysTemplate)
        button.setImage(image, for: .normal)
        button.setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular),
            forImageIn: .normal
        )
    }

    /// Draws the 9pt shuangpin sublegend. Returns the accessibility label the caller should keep.
    @discardableResult
    public static func applyShuangpinSublegend(
        to button: UIButton,
        legend: String?,
        enabled: Bool,
        fallbackAccessibilityLabel: String,
        key: String
    ) -> String {
        button.viewWithTag(shuangpinSublegendTag)?.removeFromSuperview()
        guard enabled, let legend, !legend.isEmpty else {
            button.accessibilityLabel = fallbackAccessibilityLabel
            return fallbackAccessibilityLabel
        }
        let sublabel = UILabel()
        sublabel.tag = shuangpinSublegendTag
        sublabel.text = legend
        sublabel.font = .systemFont(ofSize: 9, weight: .regular)
        sublabel.textColor = .secondaryLabel
        sublabel.textAlignment = .right
        sublabel.isAccessibilityElement = false
        sublabel.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(sublabel)
        NSLayoutConstraint.activate([
            sublabel.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -3),
            sublabel.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -2),
            sublabel.topAnchor.constraint(greaterThanOrEqualTo: button.centerYAnchor, constant: 2),
            sublabel.widthAnchor.constraint(lessThanOrEqualTo: button.widthAnchor, constant: -6),
        ])
        let label = "\(key.uppercased())，双拼 \(legend)"
        button.accessibilityLabel = label
        return label
    }
}
