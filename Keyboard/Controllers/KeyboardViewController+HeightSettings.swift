import KeyboardCore
import KeyboardPreviewUI
import UIKit

/// 来自当前扩展窗口；screenHeight 是界面方向下的整屏 pt 高，不是键盘自身高度。
struct KeyboardHeightGeometry: Equatable {
    let screenHeight: Double
    let isLandscape: Bool
}

/// 弱引用避免保留已被移除的行/面板；更新时仍使用各自原来的系数和间距。
struct KeyboardRowHeightConstraint {
    weak var constraint: NSLayoutConstraint?
    let rows: CGFloat
    let extraHeight: CGFloat
}

extension KeyboardViewController {
    static var defaultKeyboardHeightWithoutPath: CGFloat {
        CGFloat(KeyboardHeightSettings.defaultRowHeight) * 4 + 74
    }

    func prepareKeyboardHeightForAppearance(settingsSnapshot: SettingsSnapshot? = nil) {
        isKeyboardHeightManaged = true
        if keyboardHeightNeedsRead {
            let savedRowHeight: Int? = {
                if let settingsSnapshot {
                    return KeyboardHeightPreferenceStore(defaults: .standard)
                        .read(sharedSnapshot: settingsSnapshot)
                }
                return keyboardRowHeightSource()
            }()
            keyboardHeightSettings = KeyboardHeightSettings(savedRowHeight: savedRowHeight)
            keyboardHeightNeedsRead = false
            resetKeyboardHeightBudgetTrust()
            keyboardHeightGeometry = nil
            // Keep the surface visible for a new appearance: hiding it here
            // (`view.alpha = 0`) and restoring it after height resolution or UI
            // installation produced the open-presentation flash. Height resolution,
            // row-installation gating, and the missing-rows self-heal are unchanged.
        }
        _ = resolveKeyboardRowHeight(pathHeight: presentedT9PinyinPathBarHeight)
    }

    func currentKeyboardHeightGeometry() -> KeyboardHeightGeometry? {
        if let source = keyboardHeightGeometrySource { return source() }
        guard let scene = view.window?.windowScene else { return nil }
        let orientation: UIInterfaceOrientation
        if #available(iOS 26.0, *) {
            orientation = scene.effectiveGeometry.interfaceOrientation
        } else {
            orientation = scene.interfaceOrientation
        }
        guard orientation.isPortrait || orientation.isLandscape else { return nil }
        let size = scene.screen.bounds.size
        // 整屏边长按界面方向归一化，不能用键盘宽高比或物理设备方向推断。
        let height = orientation.isLandscape ? min(size.width, size.height) : max(size.width, size.height)
        guard height.isFinite, height > 0 else { return nil }
        return KeyboardHeightGeometry(screenHeight: Double(height), isLandscape: orientation.isLandscape)
    }

    @discardableResult
    func resolveKeyboardRowHeight(pathHeight: CGFloat, requestOnly: Bool = false) -> Bool {
        guard let geometry = currentKeyboardHeightGeometry() else {
            deferKeyboardHeightLayout(reason: "waitingForWindowScene")
            return false
        }
        if keyboardHeightGeometry != geometry {
            keyboardHeightGeometry = geometry
            resetKeyboardHeightBudgetTrust()
        }
        let fixedHeight =
            KeyboardSurfaceBudget.chromeHeight(
                verticalSpacing: keySpacing, groupSpacing: keyboardGroupSpacing,
                includesPathBar: false) + pathHeight
        do {
            let settings = keyboardHeightAdjustmentSession?.previewSettings ?? keyboardHeightSettings
            // PB-008：缺省（无保存值）按 254/844 连续自适应，结果不写回存储；
            // 键存在即用户手动覆盖，仍走既有夹取。横屏 screenHeight 已是短边，
            // 自适应需要长边屏高，从同一 bounds 取长边，不新增 geometry 字段。
            let desired: Int
            if settings.savedRowHeight == nil {
                let bounds = view.window?.windowScene?.screen.bounds.size
                let longEdge =
                    bounds.map { max(Double($0.width), Double($0.height)) }
                    ?? geometry.screenHeight
                desired = try settings.adaptiveRowHeight(
                    orientation: geometry.isLandscape ? .landscape : .portrait,
                    screenHeight: longEdge, fixedHeight: Double(fixedHeight),
                    pathHeight: Double(pathHeight))
            } else {
                desired = try settings.effectiveRowHeight(
                    orientation: geometry.isLandscape ? .landscape : .portrait,
                    screenHeight: geometry.screenHeight, fixedHeight: Double(fixedHeight))
            }
            let requested = fixedHeight + CGFloat(desired) * 4
            if keyboardUncompressedHeight != requested {
                // 新请求不能继承旧预算；帧观察在可见窗口首次布局后启动。
                stopKeyboardHeightBudgetFrames()
                keyboardHeightBudgetObservationExhausted = false
                keyboardHeightBudgetExhaustedHeight = nil
                keyboardAcceptedHeight = nil
                keyboardHeightBudgetRequest = KeyboardHeightBudgetRequest(height: requested)
            }
            keyboardUncompressedHeight = requested
            // 采样前只计算请求，不先改行约束再夹回，避免制造额外布局循环。
            if requestOnly { return true }
            var effective = CGFloat(desired)
            var status = "ready"
            if let accepted = keyboardAcceptedHeight {
                let available = ((accepted - fixedHeight) / 4).rounded(.down)
                let clamped = CGFloat(
                    KeyboardHeightSettings.clampHostAvailableRowHeight(Double(available)))
                if available < CGFloat(KeyboardHeightSettings.minimumRowHeight) {
                    effective = clamped
                    status = "hostBudgetClampedToMinimum"
                } else {
                    effective = min(effective, available)
                }
            }
            keyHeight = effective
            keyboardHeightConstraints.removeAll { $0.constraint == nil }
            for entry in keyboardHeightConstraints {
                let height = effective * entry.rows + entry.extraHeight
                if entry.constraint?.constant != height { entry.constraint?.constant = height }
            }
            recordKeyboardHeightStatus(status)
            keyboardHeightFallbackApplied = false
            return true
        } catch {
            deferKeyboardHeightLayout(reason: "invalidOrInsufficientGeometry")
            return false
        }
    }

    /// Geometry may be unavailable; fail open by keeping the surface visible.
    /// Row installation is gated separately on geometry-known or fallback-applied.
    private func deferKeyboardHeightLayout(reason: String) {
        keyboardHeightConstraint?.isActive = false
        recordKeyboardHeightStatus(reason)
    }

    private func recordKeyboardHeightStatus(_ status: String) {
        guard keyboardHeightStatus != status else { return }
        keyboardHeightStatus = status
        Logger.shared.debug("keyboardHeight: \(status)", category: .display)
    }

    func synchronizeKeyboardHeightLayout(isHostLayout: Bool = false) {
        guard isKeyboardHeightManaged, !isUpdatingKeyboardHeight else { return }
        isUpdatingKeyboardHeight = true
        defer { isUpdatingKeyboardHeight = false }
        // 只计算目标，不先修改行约束；低预算隐藏后也必须能重新观察宿主。
        guard resolveKeyboardRowHeight(pathHeight: presentedT9PinyinPathBarHeight, requestOnly: true)
        else { return }
        if isHostLayout, view.window != nil, hostLifecycleRecoveryGate.phase == .visible {
            observeKeyboardHostHeight()
        }
        guard resolveKeyboardRowHeight(pathHeight: presentedT9PinyinPathBarHeight) else { return }
        installPreferredKeyboardHeight()
        installKeyboardUIIfNeeded()
        if isKeyboardUIInstalled { view.alpha = 1 }
        reportKeyboardHeightToSettingsPage()
    }

    /// 把真实生效行高报给主 App 的设置页。
    ///
    /// 键盘自己改高度（例如键盘里的「重置」）只改本进程的约束，系统不会为此发
    /// `keyboardWillChangeFrame`，主 App 的键盘顶就会停在旧位置、虚线也跟着错位。
    /// 只在高度调节会话里上报，避免平时输入也发信号。
    func reportKeyboardHeightToSettingsPage() {
        guard isKeyboardHeightAdjusting else { return }
        // 总高与行高一起报：页面用 `总高 − 4×行高` 反算 chrome，才知道键盘顶到底在哪。
        KeyboardHeightReport.publish(
            rowHeight: keyHeight,
            totalHeight: keyboardHeightWithoutT9Path + presentedT9PinyinPathBarHeight,
            defaults: sharedDefaults)
    }

    private func observeKeyboardHostHeight() {
        guard let requested = keyboardUncompressedHeight, view.bounds.height > 0 else { return }
        let actual = view.bounds.height
        // A one-time shrink larger than one row must not poison later appearances.
        if let accepted = keyboardAcceptedHeight {
            let oneRow = max(keyHeight, CGFloat(KeyboardHeightSettings.minimumRowHeight))
            if actual + oneRow < accepted {
                keyboardAcceptedHeight = nil
                stopKeyboardHeightBudgetFrames()
                keyboardHeightBudgetRequest = nil
                keyboardHeightBudgetObservationExhausted = false
                keyboardHeightBudgetExhaustedHeight = nil
            }
        }
        if actual >= requested {
            stopKeyboardHeightBudgetFrames()
            keyboardHeightBudgetRequest = nil
            keyboardHeightBudgetObservationExhausted = false
            keyboardHeightBudgetExhaustedHeight = nil
            keyboardAcceptedHeight = nil
            return
        }
        guard keyboardAcceptedHeight != actual else { return }
        if keyboardHeightBudgetObservationExhausted {
            // 耗尽只由下方的一次有界恢复处理，布局变化也不能绕过总次数上限。
            return
        }
        if keyboardHeightBudgetRequest == nil {
            // 结算后的新低读数也走同一判据，不能直接采用动画中间值。
            keyboardHeightBudgetRequest = KeyboardHeightBudgetRequest(height: requested)
            keyboardAcceptedHeight = nil
        }
        guard keyboardHeightBudgetFrameObservation == nil else { return }
        keyboardHeightBudgetRequest?.begin(at: keyboardHeightBudgetNow(), height: actual)
        let identity = UUID()
        keyboardHeightBudgetObservationID = identity
        keyboardHeightBudgetFrameObservation = keyboardHeightBudgetFrameSource { [weak self] timestamp in
            guard let self, self.keyboardHeightBudgetObservationID == identity else { return }
            self.observeKeyboardHeightDisplayFrame(at: timestamp)
        }
    }

    private func observeKeyboardHeightDisplayFrame(at timestamp: CFTimeInterval) {
        guard view.window != nil, hostLifecycleRecoveryGate.phase == .visible,
            var request = keyboardHeightBudgetRequest
        else {
            stopKeyboardHeightBudgetFrames()
            return
        }
        let result = request.observe(height: view.bounds.height, at: timestamp)
        keyboardHeightBudgetRequest = request
        switch result {
        case .waiting:
            return
        case .accepted(let height):
            keyboardAcceptedHeight = height < request.height ? height : nil
        case .exhausted:
            // 不采用振荡末值；只给耗尽路径一次延后重观察机会。
            keyboardAcceptedHeight = nil
            keyboardHeightBudgetObservationExhausted = true
            keyboardHeightBudgetExhaustedHeight = view.bounds.height
            keyboardHeightBudgetRequest = nil
            stopKeyboardHeightBudgetFrames()
            synchronizeKeyboardHeightLayout()
            if request.allowsExhaustionRecovery {
                scheduleKeyboardHeightBudgetRecovery(for: request, after: timestamp)
            }
            return
        }
        keyboardHeightBudgetRequest = nil
        stopKeyboardHeightBudgetFrames()
        synchronizeKeyboardHeightLayout()
    }

    /// 仅首次耗尽调用：等待一个66.7ms信任窗口，再开一次原判据窗口；不以旧值相同拒绝恢复。
    private func scheduleKeyboardHeightBudgetRecovery(
        for request: KeyboardHeightBudgetRequest, after timestamp: CFTimeInterval
    ) {
        guard keyboardUncompressedHeight == request.height, keyboardHeightBudgetObservationExhausted,
            view.window != nil, hostLifecycleRecoveryGate.phase == .visible
        else { return }
        let startedAt = timestamp.isFinite ? timestamp : keyboardHeightBudgetNow()
        let identity = UUID()
        var samples = 0
        keyboardHeightBudgetObservationID = identity
        keyboardHeightBudgetFrameObservation = keyboardHeightBudgetFrameSource { [weak self] frameTime in
            guard let self, self.keyboardHeightBudgetObservationID == identity else { return }
            samples += 1
            let elapsed = frameTime - startedAt
            guard self.view.window != nil, self.hostLifecycleRecoveryGate.phase == .visible,
                samples < KeyboardHeightBudgetRequest.maximumFrameSamples,
                !frameTime.isFinite || elapsed <= KeyboardHeightBudgetRequest.maximumObservationDuration
            else {
                self.stopKeyboardHeightBudgetFrames()
                return
            }
            guard frameTime.isFinite, elapsed >= KeyboardHeightBudgetRequest.minimumObservationDuration else { return }
            self.stopKeyboardHeightBudgetFrames()
            self.keyboardHeightBudgetObservationExhausted = false
            self.keyboardHeightBudgetExhaustedHeight = nil
            var recovery = KeyboardHeightBudgetRequest(height: request.height)
            recovery.allowsExhaustionRecovery = false
            self.keyboardHeightBudgetRequest = recovery
            self.observeKeyboardHostHeight()
        }
    }

    /// Install default 45 pt rows and restore visibility when resolution stays dark.
    func applyKeyboardHeightFallback(reason: String = "heightFallbackApplied") {
        keyHeight = CGFloat(KeyboardHeightSettings.defaultRowHeight)
        keyboardHeightFallbackApplied = true
        let total = Self.defaultKeyboardHeightWithoutPath + presentedT9PinyinPathBarHeight
        keyboardUncompressedHeight = total
        keyboardHeightConstraints.removeAll { $0.constraint == nil }
        for entry in keyboardHeightConstraints {
            let height = keyHeight * entry.rows + entry.extraHeight
            if entry.constraint?.constant != height { entry.constraint?.constant = height }
        }
        if let constraint = keyboardHeightConstraint {
            if constraint.constant != total { constraint.constant = total }
            constraint.isActive = true
        } else {
            let constraint = view.heightAnchor.constraint(equalToConstant: total)
            constraint.priority = .defaultHigh
            constraint.isActive = true
            keyboardHeightConstraint = constraint
        }
        recordKeyboardHeightStatus(reason)
        view.alpha = 1
    }

    /// Two consecutive layout passes while attached and invisible/missing rows self-heal.
    func healKeyboardHeightVisibilityIfNeeded() {
        guard view.window != nil else {
            keyboardHeightInvisibleLayoutPasses = 0
            return
        }
        let rowsMissing = !isKeyboardUIInstalled
        let invisible = view.alpha == 0 || rowsMissing
        if invisible {
            keyboardHeightInvisibleLayoutPasses += 1
        } else {
            keyboardHeightInvisibleLayoutPasses = 0
            return
        }
        guard keyboardHeightInvisibleLayoutPasses >= 2 else { return }
        applyKeyboardHeightFallback(reason: "heightFallbackApplied")
        installKeyboardUIIfNeeded()
        view.alpha = 1
        keyboardHeightInvisibleLayoutPasses = 0
    }

    func resetKeyboardHeightBudgetTrust() {
        stopKeyboardHeightBudgetFrames()
        keyboardHeightBudgetRequest = nil
        keyboardHeightBudgetObservationExhausted = false
        keyboardHeightBudgetExhaustedHeight = nil
        keyboardAcceptedHeight = nil
        keyboardUncompressedHeight = nil
    }

    private func stopKeyboardHeightBudgetFrames() {
        keyboardHeightBudgetObservationID = nil
        keyboardHeightBudgetFrameObservation?.invalidate()
        keyboardHeightBudgetFrameObservation = nil
    }
}

/// 真实帧时间，不以布局调用次数推断宿主已稳定。时长依据见 ADR 0037。
struct KeyboardHeightBudgetRequest {
    static let minimumObservationDuration: CFTimeInterval = 4.0 / 60.0
    static let stableDuration: CFTimeInterval = 1.0 / 60.0
    static let maximumObservationDuration: CFTimeInterval = 8.0 / 60.0
    static let maximumFrameSamples = 32

    enum Result {
        case waiting
        case accepted(CGFloat)
        case exhausted
    }

    let height: CGFloat
    var allowsExhaustionRecovery = true
    private var startedAt: CFTimeInterval?
    private var changedAt: CFTimeInterval = 0
    private var previousHeight: CGFloat?
    private var samples = 0

    init(height: CGFloat) { self.height = height }

    mutating func begin(at timestamp: CFTimeInterval, height: CGFloat) {
        startedAt = timestamp
        changedAt = timestamp
        previousHeight = height
        samples = 0
    }

    mutating func observe(height actual: CGFloat, at timestamp: CFTimeInterval) -> Result {
        samples += 1
        guard timestamp.isFinite, let startedAt, timestamp >= startedAt else {
            return samples >= Self.maximumFrameSamples ? .exhausted : .waiting
        }
        guard actual.isFinite, actual > 0 else {
            return timestamp - startedAt >= Self.maximumObservationDuration
                || samples >= Self.maximumFrameSamples ? .exhausted : .waiting
        }
        if actual >= height { return .accepted(actual) }
        if previousHeight != actual {
            previousHeight = actual
            changedAt = timestamp
        }
        let elapsed = timestamp - startedAt
        if samples >= 2, elapsed >= Self.minimumObservationDuration,
            timestamp - changedAt >= Self.stableDuration
        {
            return .accepted(actual)
        }
        if elapsed >= Self.maximumObservationDuration || samples >= Self.maximumFrameSamples {
            return .exhausted
        }
        return .waiting
    }
}

@MainActor
protocol KeyboardHeightBudgetFrameObservation: AnyObject {
    func invalidate()
}

typealias KeyboardHeightBudgetFrameHandler = @MainActor (CFTimeInterval) -> Void
typealias KeyboardHeightBudgetFrameSource =
    @MainActor (@escaping KeyboardHeightBudgetFrameHandler) -> any KeyboardHeightBudgetFrameObservation

/// 只在有待判定预算时运行；弱 target 避免 display link / observer 互相保留。
@MainActor
final class KeyboardHeightBudgetDisplayLink: KeyboardHeightBudgetFrameObservation {
    private let handler: KeyboardHeightBudgetFrameHandler
    private var displayLink: CADisplayLink?

    init(handler: @escaping KeyboardHeightBudgetFrameHandler) {
        self.handler = handler
        let target = KeyboardHeightBudgetDisplayLinkTarget()
        target.observer = self
        let link = CADisplayLink(target: target, selector: #selector(KeyboardHeightBudgetDisplayLinkTarget.tick(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    func invalidate() {
        displayLink?.invalidate()
        displayLink = nil
    }

    fileprivate func tick(_ link: CADisplayLink) { handler(link.timestamp) }
}

@MainActor
private final class KeyboardHeightBudgetDisplayLinkTarget: NSObject {
    weak var observer: KeyboardHeightBudgetDisplayLink?

    @objc func tick(_ link: CADisplayLink) {
        guard let observer else {
            link.invalidate()
            return
        }
        observer.tick(link)
    }
}
