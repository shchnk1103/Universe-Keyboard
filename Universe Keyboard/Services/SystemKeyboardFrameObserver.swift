import KeyboardCore
import Observation
import QuartzCore
import UIKit
import os

/// 系统键盘在窗口里的位置：既是“键盘是否可见”的唯一判据，也是指示器停靠的上界。
///
/// 只观察系统通知，不假设键盘一定由哪个输入模式呈现——第三方键盘、系统键盘
/// 走的是同一条 `keyboardWillShow/ChangeFrame/Hide` 通道。frame 保持屏幕坐标，
/// 由视图在窗口坐标系里换算，避免安全区或窗口尺寸差异带来偏移。
@MainActor
@Observable
final class SystemKeyboardFrameObserver {
    /// 键盘在屏幕坐标里的 frame；键盘不可见时为 `nil`。
    private(set) var frame: CGRect?

    /// 最近一次收到系统键盘 frame 通知的单调时间（`CACurrentMediaTime`）。
    ///
    /// 与键盘自报高度的 `lastReportTime` 比新旧：系统 frame 不旧于最新报告时，
    /// 它就是真实键盘顶，优先于自报高度换算出的上沿。键盘不可见时为 `nil`。
    private(set) var lastFrameTime: CFTimeInterval?

    /// 观察令牌只在主线程的 `start()` / `stop()` 与对象的 `deinit` 里读写。
    ///
    /// `NSObjectProtocol` 不是 `Sendable`，而 `deinit` 是 nonisolated 的，所以令牌
    /// 放在带锁的盒子里：主线程从盒子里取放，`deinit` 也只需抱着盒子注销，
    /// 不需要退出隔离检查。
    @ObservationIgnored private let tokens = OSAllocatedUnfairLock<[NSObjectProtocol]>(uncheckedState: [])
    @ObservationIgnored private let center: NotificationCenter

    /// 注册留给 `start()`：SwiftUI 每次重建页面结构体都会构造一个临时实例，
    /// 这里不能有注册/注销的副作用。
    init(center: NotificationCenter = .default) {
        self.center = center
    }

    deinit {
        tokens.withLockUnchecked { stored in
            for token in stored { NotificationCenter.default.removeObserver(token) }
        }
    }

    /// 开始观察；重复调用不会重复注册。
    func start() {
        guard tokens.withLockUnchecked({ $0.isEmpty }) else { return }
        let names: [Notification.Name] = [
            UIResponder.keyboardWillShowNotification,
            UIResponder.keyboardWillChangeFrameNotification,
            UIResponder.keyboardWillHideNotification,
        ]
        let registered = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // Notification 本身不是 Sendable：只把可发送的取值带进主线程。
                let hidden = note.name == UIResponder.keyboardWillHideNotification
                let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                MainActor.assumeIsolated { self?.apply(isHidden: hidden, frame: end) }
            }
        }
        tokens.withLockUnchecked { stored in stored = registered }
    }

    /// 停止观察并丢弃位置；页面离开时必须调用，否则会跟着下一次键盘出现再显示指示器。
    func stop() {
        let removed = tokens.withLockUnchecked { stored -> [NSObjectProtocol] in
            defer { stored.removeAll() }
            return stored
        }
        for token in removed { center.removeObserver(token) }
        frame = nil
        lastFrameTime = nil
    }

    private func apply(isHidden: Bool, frame end: CGRect?) {
        guard !isHidden, let end else {
            frame = nil
            lastFrameTime = nil
            KeyboardHeightGuideDiagnostics.trace("frame hidden")
            return
        }
        frame = end
        lastFrameTime = CACurrentMediaTime()
        KeyboardHeightGuideDiagnostics.trace(
            "frame screen minY=\(KeyboardHeightGuideDiagnostics.format(end.minY))"
                + " height=\(KeyboardHeightGuideDiagnostics.format(end.height))"
                + " at=\(KeyboardHeightGuideDiagnostics.format(self.lastFrameTime.map { CGFloat($0) }))")
    }
}

/// 键盘自报的真实高度（行高 + 总高）：键盘里的「重置」等改动只发生在扩展进程，系统不会
/// 因此发 `keyboardWillChangeFrame`，只靠 `SystemKeyboardFrameObserver` 会让虚线停在旧位置。
/// 页面据此把草稿拉回真实高度，键盘静止时指示器始终贴着键盘顶。
struct KeyboardActualHeightReport: Equatable {
    /// 真实生效行高（整数点）。
    let rowHeight: Int
    /// 真实键盘总高（点），含 chrome 与（九键时的）拼音路径条。
    let totalHeight: CGFloat

    /// `总高 − 4×行高`：26 键是 74，九键含路径条是 108。
    var chrome: CGFloat { totalHeight - 4 * CGFloat(rowHeight) }
}

@MainActor
@Observable
final class KeyboardActualHeightObserver {
    /// 扩展报告的真实高度；尚未收到过完整报告时为 `nil`。
    private(set) var report: KeyboardActualHeightReport?

    /// 报告是否来自**本次会话内的实时信号**。
    ///
    /// `start()` 读到的可能是上一次会话留在 App Group 里的历史值；只有 Darwin
    /// 信号带来的报告才说明键盘刚刚真的改了高度（重置等）。系统键盘 frame 通知
    /// 在这种改动里可能不触发，历史值不能用来判断“frame 已过期”。
    private(set) var hasLiveReport = false

    /// 最近一次收到实时高度报告的单调时间（`CACurrentMediaTime`）。
    ///
    /// 与系统 frame 的 `lastFrameTime` 比新旧：报告比 frame 新时才代表“仅报告变化”
    /// （键盘里的重置不触发 frame），这时才需要用报告换算的键盘顶。
    private(set) var lastReportTime: CFTimeInterval?

    private let defaults: UserDefaults?
    @ObservationIgnored private var signalObserver: KeyboardPreviewSignalObserver?

    init(defaults: UserDefaults? = UserDefaults(suiteName: universeAppGroupID)) {
        self.defaults = defaults
    }

    deinit {}

    /// 进入页面：先读一次现存值（可能是上一次会话留下的），再订阅后续报告。
    func start() {
        report = currentReport()
        hasLiveReport = false
        lastReportTime = nil
        signalObserver = KeyboardPreviewSignalObserver(name: KeyboardHeightReport.name) { [weak self] in
            self?.handleSignal()
        }
    }

    func stop() {
        signalObserver = nil
        hasLiveReport = false
        lastReportTime = nil
    }

    /// Darwin 回调边界，测试可单独驱动。
    func handleSignal() {
        guard let report = currentReport() else { return }
        self.report = report
        hasLiveReport = true
        lastReportTime = CACurrentMediaTime()
    }

    private func currentReport() -> KeyboardActualHeightReport? {
        guard let rowHeight = KeyboardHeightReport.read(defaults: defaults),
            let totalHeight = KeyboardHeightReport.readTotalHeight(defaults: defaults)
        else { return nil }
        return KeyboardActualHeightReport(rowHeight: rowHeight, totalHeight: totalHeight)
    }
}

/// 键盘里的 `取消 / 确认` 必须把主 App 带回上一页：扩展先写 App Group 再发 Darwin 通知，
/// 这里读出记录并按 token 去重，避免本次页面自己的收尾记录把下一次进入立刻弹回去。
@MainActor
final class KeyboardHeightPageExitMonitor {
    /// 请求收起键盘并返回上一页；同一页面生命周期内最多触发一次。
    var onDismiss: (() -> Void)?

    private let defaults: UserDefaults?
    private var signalObserver: KeyboardPreviewSignalObserver?
    private var handledToken: UUID?
    private(set) var didRequestDismiss = false

    init(defaults: UserDefaults? = UserDefaults(suiteName: universeAppGroupID)) {
        self.defaults = defaults
    }

    /// 进入页面：把当前记录当作历史，只对新记录作出反应。
    func start() {
        handledToken = KeyboardPreviewHeightExit.read(defaults: defaults)?.token
        didRequestDismiss = false
        signalObserver = KeyboardPreviewSignalObserver { [weak self] in
            self?.handleSignal()
        }
    }

    func stop() {
        signalObserver = nil
        handledToken = nil
    }

    /// Darwin 通知回调边界，测试可单独驱动。
    func handleSignal() {
        guard let exit = KeyboardPreviewHeightExit.read(defaults: defaults) else { return }
        guard exit.token != handledToken else { return }
        handledToken = exit.token
        guard exit.dismissesPage, !didRequestDismiss else { return }
        didRequestDismiss = true
        onDismiss?()
    }
}
