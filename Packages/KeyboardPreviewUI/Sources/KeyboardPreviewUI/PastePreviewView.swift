import UIKit

@MainActor
final public class PastePreviewView: UIControl {
    /// UI-107-PASTE-CLOSE-HITBOX-001 (design Part A): fixed close hit target.
    /// Deliberately not derived from the candidate-bar height: a later bar
    /// height change must not silently shrink this touch area.
    enum CloseTarget {
        static let width: CGFloat = 44
        static let height: CGFloat = 46
        static let glyphPointSize: CGFloat = 14
        static let trailingInset: CGFloat = 0
        static let textSpacing: CGFloat = 4
    }

    private let titleLabel = UILabel()
    private let summaryLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    public var onCannotFit: (() -> Void)?
    /// PB-013 关闭按钮动作回调：由控制器写入 closed 抑制并收栏（不粘贴）。
    public var onClose: (() -> Void)?

    /// PASTE-BAR-B-CODE-001：中性未读入口。不显示任何剪贴板内容，只提示
    /// 「点按粘贴」；点按后由会话执行本外观唯一一次显式读取。
    public static func makeNeutralEntry() -> PastePreviewView {
        let view = PastePreviewView(
            summary: String(localized: "点按粘贴"),
            isLink: false,
            detail: String(localized: "读取剪贴板内容"),
            showsClose: false,
            identifier: "keyboard.paste.neutral"
        )
        view.accessibilityLabel = String(localized: "点按粘贴")
        return view
    }

    public convenience init(summary: String, isLink: Bool) {
        self.init(
            summary: summary,
            isLink: isLink,
            detail: isLink ? String(localized: "点按粘贴链接") : String(localized: "点按粘贴"),
            showsClose: true,
            identifier: "keyboard.paste.preview"
        )
    }

    private init(summary: String, isLink: Bool, detail: String, showsClose: Bool, identifier: String) {
        super.init(frame: .zero)
        accessibilityIdentifier = identifier
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "粘贴，\(summary)"
        let image = UIImageView(image: UIImage(systemName: "doc.on.clipboard"))
        image.tintColor = KeyboardDesignTokens.CandidateActionAppearance.symbolColor
        image.contentMode = .center
        image.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 17)
        titleLabel.text = summary
        titleLabel.textColor = .label
        summaryLabel.text = detail
        updateFonts()
        summaryLabel.textColor = KeyboardDesignTokens.CandidateActionAppearance.symbolColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.tintColor = KeyboardDesignTokens.CandidateActionAppearance.symbolColor
        closeButton.accessibilityIdentifier = "keyboard.paste.preview.close"
        closeButton.accessibilityLabel = "关闭预览"
        closeButton.setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: CloseTarget.glyphPointSize, weight: .medium),
            forImageIn: .normal)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.isHidden = !showsClose
        closeButton.isAccessibilityElement = showsClose
        let stack = UIStackView(arrangedSubviews: [titleLabel, summaryLabel])
        stack.axis = .vertical
        stack.spacing = 0
        stack.isUserInteractionEnabled = false
        addSubview(image)
        addSubview(stack)
        addSubview(closeButton)
        image.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: leadingAnchor),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 28),
            image.heightAnchor.constraint(equalToConstant: 28),
            stack.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
            stack.trailingAnchor.constraint(
                equalTo: closeButton.leadingAnchor, constant: -CloseTarget.textSpacing),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.trailingAnchor.constraint(
                equalTo: trailingAnchor, constant: -CloseTarget.trailingInset),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: CloseTarget.width),
            closeButton.heightAnchor.constraint(equalToConstant: CloseTarget.height),
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
            (view: PastePreviewView, _: UITraitCollection) in
            view.updateFonts()
            if !view.fitsCandidateBar { view.onCannotFit?() }
        }
    }

    /// PASTE-BAR-LIVE-REFRESH-001: replace the preview text in place.
    ///
    /// The view identity, frame and candidate-bar slot stay untouched; only the
    /// two labels cross-fade (0.18 s). Reduce Motion swaps the text directly.
    /// Height never changes: both labels keep their single-line truncation and
    /// the bar owns the height constraint.
    public private(set) var contentRevision = 0
    public private(set) var lastUpdateWasAnimated = false
    /// Injectable for tests; production reads the system Reduce Motion switch.
    public var isReduceMotionEnabled: () -> Bool = { UIAccessibility.isReduceMotionEnabled }

    public func update(summary: String, isLink: Bool) {
        let detail = isLink ? String(localized: "点按粘贴链接") : String(localized: "点按粘贴")
        accessibilityLabel = "粘贴，\(summary)"
        contentRevision += 1
        guard !isReduceMotionEnabled() else {
            lastUpdateWasAnimated = false
            titleLabel.text = summary
            summaryLabel.text = detail
            return
        }
        lastUpdateWasAnimated = true
        UIView.transition(
            with: self,
            duration: 0.18,
            options: [.transitionCrossDissolve, .allowUserInteraction]
        ) {
            self.titleLabel.text = summary
            self.summaryLabel.text = detail
        }
    }

    @objc private func closeTapped() { onClose?() }

    private func updateFonts() {
        titleLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: 15, weight: .semibold), compatibleWith: traitCollection)
        summaryLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .systemFont(ofSize: 12), compatibleWith: traitCollection)
    }

    public var fitsCandidateBar: Bool {
        titleLabel.font.pointSize <= 18 && titleLabel.font.lineHeight + summaryLabel.font.lineHeight <= 46
    }

    @available(*, unavailable)
    required public init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
