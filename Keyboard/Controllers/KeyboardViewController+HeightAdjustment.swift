import KeyboardCore
import KeyboardPreviewUI
import UIKit

extension KeyboardViewController {
    /// Darwin 通知不带载荷：高度预览只在抬手后收到一次值，样式预览则就地刷新字体。
    func refreshSettingsPreview() {
        guard isKeyboardUIInstalled else { return }
        if isKeyboardHeightAdjusting,
            let rowHeight = sharedDefaults?.object(forKey: KeyboardPreviewNotification.heightKey) as? Int
        {
            previewKeyboardRowHeight(Double(rowHeight))
            endKeyboardHeightDrag()
            return
        }
        guard isStylePreview else { return }
        refreshStylePreviewInPlace()
    }

    var isKeyboardHeightAdjusting: Bool { keyboardHeightAdjustmentSession != nil }

    /// 跟随宿主文档回调观察标记；已消费标记在退出后仍保持消费状态。
    func synchronizeKeyboardHeightAdjustment(before: String?, after: String?, documentIdentifier: UUID?) {
        let token = KeyboardHeightAdjustmentMarker.token(before: before, after: after)
        if let session = keyboardHeightAdjustmentSession {
            guard documentIdentifier == session.documentIdentifier else {
                finishKeyboardHeightAdjustment(.hostChanged)
                return
            }
            guard token == session.token else {
                finishKeyboardHeightAdjustment(.pageLeft)
                return
            }
            return
        }
        guard keyboardHeightAdjustmentAcceptsMarkers, let token, let documentIdentifier,
            isKeyboardUIInstalled, keyboardHeightStatus == "ready",
            keyboardHeightAdjustmentTokenConsumer(token)
        else { return }
        keyboardHeightAdjustmentSession = KeyboardHeightAdjustmentSession(
            token: token, documentIdentifier: documentIdentifier,
            originalSettings: keyboardHeightSettings,
            previewSettings: KeyboardHeightSettings(savedRowHeight: Int(keyHeight)))

        // 先收束正在追踪的手势，避免定时连删或长按提交穿透新遮罩。
        endDeleteGestureSession(restoreAppearance: true, reason: .cancelled)
        dismissVariantPopup(animated: false)
        keyCalloutView?.dismiss()
        endSpaceCursorMovementForHeightAdjustment()
        resetAllKeyPressVisualState()
        if isCandidateExpanded {
            isCandidateExpanded = false
            dismissExpandedCandidatePanel(animated: false)
        }
        if isPinyinPathExpanded { dismissPinyinPathExpandedPanel(animated: false) }

        let overlay = KeyboardHeightAdjustmentOverlay()
        overlay.onAccessibilityAdjustment = { [weak self] increment in
            self?.adjustKeyboardHeightAccessibility(increment: increment)
        }
        overlay.resetButton.addTarget(self, action: #selector(resetKeyboardHeightPreview), for: .touchUpInside)
        overlay.cancelButton.addTarget(self, action: #selector(cancelKeyboardHeightAdjustment), for: .touchUpInside)
        overlay.confirmButton.addTarget(self, action: #selector(confirmKeyboardHeightAdjustment), for: .touchUpInside)
        overlay.resetConfirmButton.addTarget(
            self, action: #selector(confirmKeyboardHeightReset), for: .touchUpInside)
        overlay.resetCancelButton.addTarget(
            self, action: #selector(dismissKeyboardHeightResetSheet), for: .touchUpInside)
        overlay.onEscape = { [weak self] in self?.cancelKeyboardHeightAdjustment() }
        keyboardHeightAdjustmentOverlay = overlay
        view.addSubview(overlay)
        layoutKeyboardHeightAdjustmentOverlay()
        configureHeightDragSurface(overlay)
        Logger.shared.debug("keyboardHeightAdjustment: entered", category: .display)
        UIAccessibility.post(notification: .layoutChanged, argument: overlay)
    }

    /// 会话期外层表面高度：整个调节过程保持在这个最大表面高度，
    /// 松手只更新按键区行高，确认 / 取消 / 退出才恢复，第二次拖动不会重撑。
    func keyboardHeightAdjustmentMaxSurfaceHeight() -> CGFloat? {
        guard let maximum = keyboardHeightAdjustmentMaximum() else { return nil }
        return KeyboardSurfaceBudget.surfaceHeight(
            rowHeight: Double(maximum),
            verticalSpacing: keySpacing,
            groupSpacing: keyboardGroupSpacing,
            includesPathBar: false) + presentedT9PinyinPathBarHeight
    }

    func pinKeyboardSurfaceForHeightAdjustment() {
        guard let surface = keyboardHeightAdjustmentMaxSurfaceHeight() else { return }
        if let constraint = keyboardHeightConstraint {
            constraint.constant = surface
            constraint.isActive = true
            return
        }
        let constraint = view.heightAnchor.constraint(equalToConstant: surface)
        constraint.priority = .defaultHigh
        constraint.isActive = true
        keyboardHeightConstraint = constraint
    }

    /// 直接单指拖动：`.began` 不改变外层高度，`.changed` 只移动虚线，
    /// `.ended` 才把行高预览一次。
    private func configureHeightDragSurface(_ overlay: KeyboardHeightAdjustmentOverlay) {
        pinKeyboardSurfaceForHeightAdjustment()
        view.layoutIfNeeded()
        guard let session = keyboardHeightAdjustmentSession,
            let surface = keyboardHeightAdjustmentMaxSurfaceHeight(),
            let maximum = keyboardHeightAdjustmentMaximum()
        else { return }
        // chrome 是固定的非键盘行部分（含拼音路径条），与当前 pending 行高无关。
        // 由 surface = chrome + 4 * maximum 反解；用 pending 会把 lineY 算成恒 0。
        let chrome = surface - 4 * CGFloat(maximum)
        let currentPreview = chrome + 4 * CGFloat(session.pendingRowHeight)
        let minimumPreview = chrome + 4 * CGFloat(KeyboardHeightSettings.minimumRowHeight)
        overlay.configureGuide(
            // pending < maximum 时，lineY = 4 * (maximum - pending)：留在真实键盘顶。
            lineY: surface - currentPreview,
            minLineY: 0,
            // 下拖夹在最矮键盘顶，绝不越过最小行高。
            maxLineY: max(0, surface - minimumPreview)
        )
        overlay.onDragCancelled = { [weak self] in self?.cancelKeyboardHeightDrag() }
        overlay.onDragEnded = { [weak self] finalLineY in
            guard let self else { return }
            let preview = surface - finalLineY
            let rowHeight = Int(((preview - chrome) / 4).rounded())
            // 松手只预览一次行高；真实键盘行约束在外层最大表面高度内更新。
            previewKeyboardRowHeight(Double(rowHeight))
            endKeyboardHeightDrag()
        }
    }

    /// 意图上限只由产品方向封顶决定；宿主预算只影响本次显示。
    func keyboardHeightAdjustmentMaximum() -> Int? {
        guard let geometry = currentKeyboardHeightGeometry() else { return nil }
        let fixedHeight =
            KeyboardSurfaceBudget.chromeHeight(
                verticalSpacing: keySpacing, groupSpacing: keyboardGroupSpacing,
                includesPathBar: false) + presentedT9PinyinPathBarHeight
        guard
            let maximum = try? KeyboardHeightSettings(savedRowHeight: Int.max).effectiveRowHeight(
                orientation: geometry.isLandscape ? .landscape : .portrait,
                screenHeight: geometry.screenHeight, fixedHeight: Double(fixedHeight))
        else { return nil }
        return maximum
    }

    func previewKeyboardRowHeight(_ value: Double) {
        guard value.isFinite, var session = keyboardHeightAdjustmentSession,
            let maximum = keyboardHeightAdjustmentMaximum()
        else { return }
        session.stage(value, maximum: maximum)
        keyboardHeightAdjustmentSession = session
        updateKeyboardHeightPendingDisplay()
    }

    @objc func endKeyboardHeightDrag() {
        guard var session = keyboardHeightAdjustmentSession,
            let maximum = keyboardHeightAdjustmentMaximum(), session.endDrag(maximum: maximum)
        else { return }
        keyboardHeightAdjustmentSession = session
        synchronizeKeyboardHeightLayout()
        layoutKeyboardHeightAdjustmentOverlay()
    }

    @objc func cancelKeyboardHeightDrag() {
        guard var session = keyboardHeightAdjustmentSession else { return }
        session.cancelDrag()
        keyboardHeightAdjustmentSession = session
        updateKeyboardHeightPendingDisplay()
    }

    func adjustKeyboardHeightAccessibility(increment: Bool) {
        guard var session = keyboardHeightAdjustmentSession,
            let maximum = keyboardHeightAdjustmentMaximum()
        else { return }
        session.adjustAccessibility(increment: increment, maximum: maximum)
        keyboardHeightAdjustmentSession = session
        synchronizeKeyboardHeightLayout()
        layoutKeyboardHeightAdjustmentOverlay()
    }

    /// 第一段：只把面板切成二段确认，不 present 任何控制器，键盘保持当前输入模式。
    @objc func resetKeyboardHeightPreview() {
        keyboardHeightAdjustmentOverlay?.showResetConfirmation()
    }

    @objc func dismissKeyboardHeightResetSheet() {
        keyboardHeightAdjustmentOverlay?.hideResetConfirmation()
    }

    /// 仅在二段确认里点头后才调用：回到默认行高，并立即把真实键盘改到该高度。
    /// 整个过程不切输入模式，因此不会掉回系统键盘。
    @objc func confirmKeyboardHeightReset() {
        applyKeyboardHeightReset()
        keyboardHeightAdjustmentOverlay?.hideResetConfirmation()
    }

    /// 重置只回到默认值并立即生效；保存与否仍由 `确认` 决定。
    func applyKeyboardHeightReset() {
        guard var session = keyboardHeightAdjustmentSession,
            let maximum = keyboardHeightAdjustmentMaximum()
        else { return }
        session.reset()
        session.applyPending(maximum: maximum)
        keyboardHeightAdjustmentSession = session
        synchronizeKeyboardHeightLayout()
        layoutKeyboardHeightAdjustmentOverlay()
    }

    private func updateKeyboardHeightPendingDisplay() {
        guard let session = keyboardHeightAdjustmentSession else { return }
        keyboardHeightAdjustmentOverlay?.update(rowHeight: session.pendingRowHeight)
    }

    @objc func cancelKeyboardHeightAdjustment() {
        finishKeyboardHeightAdjustment(.cancelled)
        dismissKeyboard()
    }

    @objc func confirmKeyboardHeightAdjustment() {
        // 重新核对 P2 几何，不能在不可显示状态保存遗留的有效值。
        guard var session = keyboardHeightAdjustmentSession,
            let maximum = keyboardHeightAdjustmentMaximum()
        else { return }
        session.applyPending(maximum: maximum)
        keyboardHeightAdjustmentSession = session
        guard resolveKeyboardRowHeight(pathHeight: presentedT9PinyinPathBarHeight)
        else { return }
        finishKeyboardHeightAdjustment(.confirmed)
        dismissKeyboard()
    }

    func finishKeyboardHeightAdjustment(_ reason: KeyboardHeightAdjustmentExit) {
        guard let session = keyboardHeightAdjustmentSession else { return }
        keyboardHeightAdjustmentSession = nil
        if reason == .confirmed {
            let saved = session.savedValue()
            keyboardRowHeightSink(saved)
            keyboardHeightSettings = KeyboardHeightSettings(savedRowHeight: saved)
        } else {
            keyboardHeightSettings = session.originalSettings
        }
        keyboardHeightAdjustmentOverlay?.removeFromSuperview()
        keyboardHeightAdjustmentOverlay = nil
        keyboardSurfaceView?.isUserInteractionEnabled = true
        keyboardSurfaceView?.accessibilityElementsHidden = false
        synchronizeKeyboardHeightLayout()
        publishKeyboardHeightExit(reason)
        Logger.shared.debug("keyboardHeightAdjustment: \(reason.rawValue)", category: .display)
    }

    /// 取消 / 确认都在键盘里结束会话：把终态写进 App Group 并发一次 Darwin 通知，
    /// 主 App 据此收起键盘并返回上一页（human-verify #6）。
    private func publishKeyboardHeightExit(_ reason: KeyboardHeightAdjustmentExit) {
        KeyboardPreviewHeightExit(reason: reason.rawValue).publish(defaults: sharedDefaults)
    }

    func layoutKeyboardHeightAdjustmentOverlay() {
        guard let overlay = keyboardHeightAdjustmentOverlay else { return }
        keyboardSurfaceView?.isUserInteractionEnabled = false
        keyboardSurfaceView?.accessibilityElementsHidden = true
        overlay.frame = view.bounds
        // 触区 canvas 可在布局中重建；最后提升遮罩，不能依赖初次 addSubview 顺序。
        view.bringSubviewToFront(overlay)
        updateKeyboardHeightPendingDisplay()
    }
}
