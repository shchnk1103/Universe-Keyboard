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
    static let handleWidth: CGFloat = 44
    static let handleHeight: CGFloat = 5
    static let handleGap: CGFloat = 2

    let resetButton = UIButton(type: .system)
    let cancelButton = UIButton(type: .system)
    let confirmButton = UIButton(type: .system)
    let resetPromptLabel = UILabel()
    let resetConfirmButton = UIButton(type: .system)
    let resetCancelButton = UIButton(type: .system)
    let handleView = UIView()
    let guideLineLayer = CAShapeLayer()

    var onEscape: (() -> Void)?
    var onAccessibilityAdjustment: ((Bool) -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragChanged: ((CGFloat) -> Void)?
    var onDragEnded: ((Int) -> Void)?
    var onDragCancelled: (() -> Void)?

    private(set) var lineY: CGFloat = 0
    private(set) var minLineY: CGFloat = 0
    private(set) var maxLineY: CGFloat = 0
    private(set) var isDragging = false
    private var dragStartLineY: CGFloat = 0
    /// KOS-APP-HEIGHT-DRAG-PROTO-001 r2：直接追踪单指触摸，零起步阈值。
    /// `UIPanGestureRecognizer` 有约 10pt 系统起步距离，`.began` 还会把那段
    /// 位移吞掉——真机上表现为「必须离开一段距离虚线和把手才动」。
    private weak var activeTouch: UITouch?
    private var touchStartY: CGFloat = 0
    /// 微信同款当前高度模式：从 pending 行高出发，按手指位移连续换算目标行高。
    private var pendingRowHeight = KeyboardHeightSettings.defaultRowHeight
    private var maximumRowHeight = KeyboardHeightSettings.defaultRowHeight
    private var overlayHeight: CGFloat = 0
    private let dimView = UIView()
    /// Emitted once per drag so device testing can read the first real displacement.
    private var hasLoggedInitialMove = false

    private let glass = UIVisualEffectView(effect: KeyboardHeightAdjustmentOverlay.panelEffect())
    private let actionRow = UIStackView()
    private let resetRow = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityViewIsModal = true
        accessibilityLabel = NSLocalizedString("键盘行高", comment: "Keyboard extension UI copy")
        accessibilityTraits.insert(.adjustable)

        guideLineLayer.fillColor = nil
        guideLineLayer.strokeColor = UIColor.label.withAlphaComponent(0.7).cgColor
        guideLineLayer.lineWidth = 1
        guideLineLayer.lineDashPattern = [6, 4]
        // KOS-APP-HEIGHT-DRAG-PROTO-001 r2：CoreAnimation 默认给图层属性加
        // 0.25s 隐式动画；逐帧改 path 会变成「拖尾」。逐键关掉动作，并在
        // updateGuideGeometry 里再用 CATransaction 包一层（双保险）。
        guideLineLayer.actions = [
            "path": NSNull(), "bounds": NSNull(),
            "position": NSNull(), "frame": NSNull(),
            "strokeColor": NSNull(),
        ]
        layer.addSublayer(guideLineLayer)

        handleView.bounds = CGRect(x: 0, y: 0, width: Self.handleWidth, height: Self.handleHeight)
        handleView.layer.cornerRadius = Self.handleHeight / 2
        handleView.backgroundColor = UIColor.label.withAlphaComponent(0.45)
        handleView.isUserInteractionEnabled = false
        handleView.accessibilityIdentifier = "keyboardHeightDragHandle"
        addSubview(handleView)

        // 下拖时顶部半透明遮罩，视觉裁在 [0, lineY]，绝不画出扩展顶边。
        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.12)
        dimView.isUserInteractionEnabled = false
        dimView.isHidden = true
        addSubview(dimView)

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
        let panelBottomCenter = glass.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -110)
        panelBottomCenter.priority = .defaultHigh
        NSLayoutConstraint.activate([
            glass.centerXAnchor.constraint(equalTo: centerXAnchor),
            panelBottomCenter,
            glass.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -12),
            glass.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            glass.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            glass.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            panel.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            panel.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            panel.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            preferredWidth,
        ])

        isMultipleTouchEnabled = false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateGuideGeometry()
    }

    func configureGuide(lineY: CGFloat, minLineY: CGFloat, maxLineY: CGFloat) {
        self.minLineY = minLineY
        self.maxLineY = max(minLineY, maxLineY)
        setGuideLineY(lineY)
    }

    /// 当前高度模式：进入时 lineY = 0（真实键盘顶），下拖范围由 pending 与
    /// 最小行高决定；向上拖越界只影响内部目标行高，不影响视觉。
    func configureCurrentHeightDrag(
        overlayHeight: CGFloat,
        pendingRowHeight: Int,
        maximumRowHeight: Int
    ) {
        self.overlayHeight = overlayHeight
        self.pendingRowHeight = pendingRowHeight
        self.maximumRowHeight = max(pendingRowHeight, maximumRowHeight)
        minLineY = 0
        maxLineY = min(
            max(0, overlayHeight),
            4 * CGFloat(max(0, pendingRowHeight - KeyboardHeightSettings.minimumRowHeight)))
        setGuideLineY(0)
    }

    private func targetRowHeight(forDelta delta: CGFloat) -> Int {
        let proposed = pendingRowHeight - Int((delta / 4).rounded())
        return min(max(proposed, KeyboardHeightSettings.minimumRowHeight), maximumRowHeight)
    }

    func setGuideLineY(_ value: CGFloat) {
        let clamped = min(max(value, minLineY), maxLineY)
        lineY = clamped
        updateGuideGeometry()
    }

    private func updateGuideGeometry() {
        // KOS-APP-HEIGHT-DRAG-PROTO-001 r2：没有 CATransaction 包裹时，
        // CAShapeLayer 的 path/frame 变更会走 0.25s 隐式动画，拖动看起来
        // 一直慢半拍。关掉动作后逐帧赋值就是逐帧生效。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width = bounds.width
        let strokeY = floor(lineY) + 0.5
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0, y: strokeY))
        path.addLine(to: CGPoint(x: width, y: strokeY))
        guideLineLayer.frame = bounds
        guideLineLayer.path = path.cgPath
        guideLineLayer.strokeColor = UIColor.label.withAlphaComponent(0.7).cgColor

        let minHandleCenterY = Self.handleHeight / 2 + 1
        let handleCenterY = max(minHandleCenterY, lineY - Self.handleGap - Self.handleHeight / 2)
        handleView.center = CGPoint(x: width / 2, y: handleCenterY)
        dimView.frame = CGRect(x: 0, y: 0, width: width, height: max(0, lineY))
        dimView.isHidden = lineY <= 0
        CATransaction.commit()
    }

    // MARK: - Direct touch tracking (zero-threshold drag)

    /// 只有落在底部玻璃面板之外的触摸才启动拖动；面板里的按钮照常自己处理点击。
    func acceptsDragTouch(at point: CGPoint) -> Bool {
        !glass.frame.contains(point)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first else {
            super.touchesBegan(touches, with: event)
            return
        }
        let point = touch.location(in: self)
        KeyboardHeightDragDiagnostics.trace(
            "touchesBegan x=\(point.x) y=\(point.y) accepted=\(self.acceptsDragTouch(at: point))")
        guard acceptsDragTouch(at: point) else {
            super.touchesBegan(touches, with: event)
            return
        }
        activeTouch = touch
        touchStartY = point.y
        dragStartLineY = lineY
        isDragging = true
        onDragBegan?()
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let active = activeTouch, touches.contains(active) else {
            super.touchesMoved(touches, with: event)
            return
        }
        // 1pt 位移立即生效：`UIPanGestureRecognizer` 的约 10pt 起步距离
        // 和 `.began` 位移吞并在 direct touch 下都不存在。
        applyDragMoved(toY: active.location(in: self).y)
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let active = activeTouch, touches.contains(active) else {
            super.touchesEnded(touches, with: event)
            return
        }
        activeTouch = nil
        guard isDragging else {
            super.touchesEnded(touches, with: event)
            return
        }
        applyDragEnded(atY: active.location(in: self).y)
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let active = activeTouch, touches.contains(active) else {
            super.touchesCancelled(touches, with: event)
            return
        }
        activeTouch = nil
        isDragging = false
        onDragCancelled?()
        super.touchesCancelled(touches, with: event)
    }

    // MARK: - Test seams (same path the touch handlers call)

    /// Mirrors `touchesBegan` after the hit decision: records the anchor Y.
    func applyDragBegan(atY y: CGFloat) {
        hasLoggedInitialMove = false
        touchStartY = y
        dragStartLineY = lineY
        isDragging = true
        onDragBegan?()
    }

    /// Mirrors `touchesMoved`: 1pt of finger travel is 1pt of line travel.
    func applyDragMoved(toY y: CGFloat) {
        guard isDragging else { return }
        if !hasLoggedInitialMove {
            hasLoggedInitialMove = true
            KeyboardHeightDragDiagnostics.trace(
                "firstMove dy=\(y - self.touchStartY) startLineY=\(self.dragStartLineY)")
        }
        // y < 0 表示手指已越过键盘顶边：视觉裁在 0，目标行高继续增长。
        let delta = y - touchStartY
        setGuideLineY(min(max(delta, 0), maxLineY))
        onDragChanged?(lineY)
    }

    /// Mirrors `touchesEnded`: commits the final Y once.
    func applyDragEnded(atY y: CGFloat) {
        guard isDragging else { return }
        let target = targetRowHeight(forDelta: y - touchStartY)
        isDragging = false
        onDragEnded?(target)
        setGuideLineY(0)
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
