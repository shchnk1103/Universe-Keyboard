import CoreFoundation
import KeyboardCore
import KeyboardPreviewUI
import UIKit

/// Darwin notifications carry no payload. The controller reloads shared settings on the main actor.
final class KeyboardPreviewSignalObserver: @unchecked Sendable {
    let onChange: @MainActor @Sendable () -> Void

    init(onChange: @escaping @MainActor @Sendable () -> Void) {
        self.onChange = onChange
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let target = Unmanaged<KeyboardPreviewSignalObserver>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor [weak target] in target?.onChange() }
            },
            KeyboardPreviewNotification.name as CFString, nil, .deliverImmediately)
    }

    deinit {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
            CFNotificationName(KeyboardPreviewNotification.name as CFString), nil)
    }
}

extension KeyboardViewController {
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
        let updated = CharacterKeyStyle(defaults: sharedDefaults)
        characterKeyStyleNeedsRead = false
        if updated != characterKeyStyle { characterKeyStyle = updated }
        candidateFontNeedsRead = true
        prepareCandidateFontForAppearance()
        reloadKeyboard()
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
        overlay.nextKeyboardButton.addTarget(
            self, action: #selector(switchKeyboardDuringHeightAdjustment), for: .touchUpInside)
        overlay.onEscape = { [weak self] in self?.cancelKeyboardHeightAdjustment() }
        keyboardHeightAdjustmentOverlay = overlay
        view.addSubview(overlay)
        layoutKeyboardHeightAdjustmentOverlay()
        Logger.shared.debug("keyboardHeightAdjustment: entered", category: .display)
        UIAccessibility.post(notification: .layoutChanged, argument: overlay)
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

    @objc func resetKeyboardHeightPreview() {
        // 重置不可撤销，先用系统 sheet 征得确认，避免误触抹掉用户设置。
        let alert = UIAlertController(
            title: "重置键盘高度", message: "将恢复默认行高，仍可取消退出本次调整。",
            preferredStyle: .actionSheet)
        alert.addAction(
            UIAlertAction(title: "重置", style: .destructive) { [weak self] _ in
                self?.applyKeyboardHeightReset()
            })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    /// 仅在重置确认 sheet 里点头确认后调用；确认前不改任何会话状态。
    func applyKeyboardHeightReset() {
        guard var session = keyboardHeightAdjustmentSession else { return }
        session.reset()
        keyboardHeightAdjustmentSession = session
        updateKeyboardHeightPendingDisplay()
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

    @objc func switchKeyboardDuringHeightAdjustment() {
        finishKeyboardHeightAdjustment(.keyboardSwitched)
        advanceToNextInputMode()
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
        Logger.shared.debug("keyboardHeightAdjustment: \(reason.rawValue)", category: .display)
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
