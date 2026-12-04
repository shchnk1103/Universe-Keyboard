import KeyboardCore
import UIKit

/// 覆盖整个输入面截获触摸：行高由设置页顶部拖动条驱动，这里把 `重置/取消/确认`
/// 直接渲染在预览键盘上。iOS 26 起用 Liquid Glass，更早系统退回 Material 毛玻璃。
final class KeyboardHeightAdjustmentOverlay: UIView {
    let valueLabel = UILabel()
    let resetButton = UIButton(type: .system)
    let cancelButton = UIButton(type: .system)
    let confirmButton = UIButton(type: .system)
    let nextKeyboardButton = UIButton(type: .system)
    var onEscape: (() -> Void)?
    var onAccessibilityAdjustment: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityViewIsModal = true
        accessibilityLabel = "键盘行高"
        accessibilityTraits.insert(.adjustable)

        let glass = UIVisualEffectView(effect: Self.panelEffect())
        glass.layer.cornerRadius = 16
        glass.clipsToBounds = true
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        let panel = UIStackView()
        panel.axis = .vertical
        panel.spacing = 8
        panel.isLayoutMarginsRelativeArrangement = true
        panel.directionalLayoutMargins = .init(top: 12, leading: 16, bottom: 12, trailing: 16)
        panel.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(panel)

        valueLabel.font = .preferredFont(forTextStyle: .headline)
        valueLabel.textColor = .label
        valueLabel.textAlignment = .center
        valueLabel.adjustsFontForContentSizeCategory = true
        panel.addArrangedSubview(valueLabel)

        let actions = UIStackView()
        actions.distribution = .fillEqually
        actions.spacing = 8
        for (button, title, identifier) in [
            (nextKeyboardButton, "", "keyboardHeightNextKeyboard"),
            (resetButton, "重置", "keyboardHeightReset"),
            (cancelButton, "取消", "keyboardHeightCancel"),
            (confirmButton, "确认", "keyboardHeightConfirm"),
        ] {
            button.setTitle(title, for: .normal)
            button.tintColor = .label
            button.accessibilityIdentifier = identifier
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            actions.addArrangedSubview(button)
        }
        nextKeyboardButton.setImage(UIImage(systemName: "globe"), for: .normal)
        nextKeyboardButton.accessibilityLabel = "切换键盘"
        panel.addArrangedSubview(actions)

        let preferredWidth = glass.widthAnchor.constraint(equalTo: widthAnchor, constant: -24)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            glass.centerXAnchor.constraint(equalTo: centerXAnchor),
            glass.centerYAnchor.constraint(equalTo: centerYAnchor),
            glass.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            glass.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            glass.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            panel.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            panel.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            panel.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            preferredWidth,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 面板材质：iOS 26+ 的 Liquid Glass，更早系统使用系统 Material 毛玻璃。
    private static func panelEffect() -> UIVisualEffect {
        if #available(iOS 26.0, *) {
            return UIGlassEffect(style: .regular)
        }
        return UIBlurEffect(style: .systemMaterial)
    }

    override func accessibilityIncrement() { onAccessibilityAdjustment?(true) }

    override func accessibilityDecrement() { onAccessibilityAdjustment?(false) }

    override func accessibilityPerformEscape() -> Bool {
        onEscape?()
        return true
    }

    func update(rowHeight: Int) {
        accessibilityValue = "\(rowHeight) 点"
        valueLabel.text = "键盘行高 · \(rowHeight) 点"
    }
}
