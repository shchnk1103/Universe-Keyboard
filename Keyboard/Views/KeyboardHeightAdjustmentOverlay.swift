import KeyboardCore
import UIKit

/// 覆盖整个输入面截获触摸：行高由设置页的窗口层拖动指示器驱动，这里只把
/// `重置 / 取消 / 确认` 直接渲染在预览键盘上。iOS 26 起用 Liquid Glass，
/// 更早系统退回 Material 毛玻璃。
///
/// 重置的确认在面板内完成，**不**present 任何控制器：从键盘扩展里弹出
/// `UIAlertController` 会让系统输入会话失活，键盘被切回系统键盘
/// （human-verify #5）。内置确认既保住当前键盘，也保留不可撤销操作的二段确认。
final class KeyboardHeightAdjustmentOverlay: UIView {
    let resetButton = UIButton(type: .system)
    let cancelButton = UIButton(type: .system)
    let confirmButton = UIButton(type: .system)
    let resetPromptLabel = UILabel()
    let resetConfirmButton = UIButton(type: .system)
    let resetCancelButton = UIButton(type: .system)
    var onEscape: (() -> Void)?
    var onAccessibilityAdjustment: ((Bool) -> Void)?

    private let actionRow = UIStackView()
    private let resetRow = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityViewIsModal = true
        accessibilityLabel = NSLocalizedString("键盘行高", comment: "Keyboard extension UI copy")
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

        actionRow.axis = .horizontal
        actionRow.distribution = .fillEqually
        actionRow.spacing = 8
        for (button, title, identifier) in [
            (resetButton, NSLocalizedString("重置", comment: "Keyboard extension UI copy"), "keyboardHeightReset"),
            (cancelButton, NSLocalizedString("取消", comment: "Keyboard extension UI copy"), "keyboardHeightCancel"),
            (confirmButton, NSLocalizedString("确认", comment: "Keyboard extension UI copy"), "keyboardHeightConfirm"),
        ] {
            button.setTitle(title, for: .normal)
            button.tintColor = .label
            button.accessibilityIdentifier = identifier
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            actionRow.addArrangedSubview(button)
        }
        panel.addArrangedSubview(actionRow)

        resetRow.axis = .vertical
        resetRow.spacing = 8
        resetRow.isHidden = true
        resetPromptLabel.text = NSLocalizedString("将键盘高度恢复为默认值。", comment: "Keyboard extension UI copy")
        resetPromptLabel.font = .preferredFont(forTextStyle: .footnote)
        resetPromptLabel.textColor = .secondaryLabel
        resetPromptLabel.textAlignment = .center
        resetPromptLabel.adjustsFontForContentSizeCategory = true
        resetRow.addArrangedSubview(resetPromptLabel)
        let resetActions = UIStackView()
        resetActions.axis = .horizontal
        resetActions.distribution = .fillEqually
        resetActions.spacing = 8
        for (button, title, identifier) in [
            (
                resetConfirmButton, NSLocalizedString("确认重置", comment: "Keyboard extension UI copy"),
                "keyboardHeightResetConfirm"
            ),
            (
                resetCancelButton, NSLocalizedString("取消", comment: "Keyboard extension UI copy"),
                "keyboardHeightResetCancel"
            ),
        ] {
            button.setTitle(title, for: .normal)
            button.tintColor = .label
            button.accessibilityIdentifier = identifier
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            resetActions.addArrangedSubview(button)
        }
        resetRow.addArrangedSubview(resetActions)
        panel.addArrangedSubview(resetRow)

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

    /// 第一段：请求重置，等到用户真的确认才动会话。全程不离开当前键盘。
    func showResetConfirmation() {
        actionRow.isHidden = true
        resetRow.isHidden = false
        UIAccessibility.post(notification: .screenChanged, argument: resetPromptLabel)
    }

    func hideResetConfirmation() {
        resetRow.isHidden = true
        actionRow.isHidden = false
    }

    var isConfirmingReset: Bool { !resetRow.isHidden }

    override func accessibilityIncrement() { onAccessibilityAdjustment?(true) }

    override func accessibilityDecrement() { onAccessibilityAdjustment?(false) }

    override func accessibilityPerformEscape() -> Bool {
        onEscape?()
        return true
    }

    /// 可见的数值行已被移除（human-verify #2）；数值只通过辅助功能朗读。
    func update(rowHeight: Int) {
        accessibilityValue = String(localized: "\(rowHeight) 点")
    }
}
