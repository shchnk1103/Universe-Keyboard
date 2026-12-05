import SwiftUI
import UIKit

/// 目标键盘顶边的位置只按屏幕绝对坐标计算：从窗口底边向上 `previewHeight`。
///
/// 不参考安全区、导航栏或自身 frame 的来源——预览高度本身就是“离屏幕底边多高”，
/// 所以虚线与把手也必须以窗口（= 屏幕）底边为基准，否则会和真实键盘错开一段安全区。
enum KeyboardHeightGuideGeometry {
    /// 把手高度（点）。把手整个画在虚线上方，不和虚线重叠。
    static let handleHeight: CGFloat = 5
    /// 把手宽（点）。
    static let handleWidth: CGFloat = 44
    /// 把手底边与虚线之间的呼吸位（点）。
    static let handleGap: CGFloat = 2
    /// 停靠留白：目标线落到键盘体内时，虚线只比键盘顶边高一点点。
    ///
    /// 虚线停在键盘顶边上方 2 点：再往下会被键盘窗口的圆角与投影吃掉；
    /// 把手另由 `handleCenterY` 抬到虚线上方，整条把手不见到键盘窗口，
    /// 因此「贴住键盘顶」和「把手不被遮挡」可以同时成立。
    static var parkedInset: CGFloat { handleGap }

    /// 把手中心 Y：整个把手落在虚线上方，底边离虚线 `handleGap`。
    static func handleCenterY(lineY: CGFloat) -> CGFloat { lineY - handleGap - handleHeight / 2 }

    static func lineY(viewHeight: CGFloat, previewHeight: CGFloat) -> CGFloat {
        guard viewHeight.isFinite, viewHeight > 0, previewHeight.isFinite else { return 0 }
        return min(max(viewHeight - previewHeight, 0), viewHeight)
    }

    /// 指示器（虚线 + 把手）唯一使用的高度。`keyboardTop` 是键盘上沿在窗口内的 Y；
    /// 目标高度低于键盘当前高度时整条指示器停靠在键盘上方，而不是钻到键盘体下面。
    ///
    /// `reportedKeyboardTop` 是键盘**自报**真实高度换算出来的键盘上沿：键盘里的
    /// 「重置」等改动不触发系统 `keyboardWillChangeFrame`，系统 frame 因此停在旧值，
    /// 拿它当上界会把虚线钉在过期的键盘顶边。重置到更矮的键盘后必须用自报高度算出的
    /// 真实上沿，否则虚线停在旧高度上方，怎么拖都落不到新键盘顶。
    /// 自报高度优先于可能过期的系统 frame。
    static func indicatorY(
        windowHeight: CGFloat,
        targetHeight: CGFloat,
        keyboardTop: CGFloat?,
        reportedKeyboardTop: CGFloat? = nil
    ) -> CGFloat {
        let height = windowHeight.isFinite && windowHeight > 0 ? windowHeight : 0
        var y = lineY(viewHeight: height, previewHeight: targetHeight)
        let effectiveTop = reportedKeyboardTop ?? keyboardTop
        if let effectiveTop, effectiveTop.isFinite, effectiveTop > 0 {
            y = min(y, effectiveTop - parkedInset)
        }
        return min(max(y, 0), height)
    }
}

/// 120Hz 虚线目标线。由 `CADisplayLink` 逐帧驱动重绘，而不是由 SwiftUI 状态变化碰巧重画；
/// 拖动时即使数值未变，线条也按屏幕刷新率持续刷新。
final class KeyboardTargetHeightGuideView: UIView {
    private let proxy = KeyboardTargetHeightGuideDisplayLinkProxy()
    private(set) var displayLink: CADisplayLink?
    private(set) var redrawRequests = 0

    /// 目标键盘高度（自窗口底边向上）。
    var previewHeight: CGFloat = 0 {
        didSet { requestRedraw() }
    }

    var isRunning: Bool { displayLink != nil }

    static let frameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        proxy.view = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func start() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: proxy, selector: #selector(KeyboardTargetHeightGuideDisplayLinkProxy.tick))
        link.preferredFrameRateRange = Self.frameRateRange
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    /// 每帧请求重绘；逐帧刷新才是“120Hz 虚线”的实际机制。
    func displayTick() {
        requestRedraw()
    }

    override func draw(_ rect: CGRect) {
        guard previewHeight.isFinite, previewHeight > 0, bounds.width > 0, bounds.height > 0 else { return }
        let y = KeyboardHeightGuideGeometry.lineY(viewHeight: bounds.height, previewHeight: previewHeight)
        guard y > 0, y < bounds.height else { return }
        let lineY = floor(y) + 0.5

        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0, y: lineY))
        path.addLine(to: CGPoint(x: bounds.width, y: lineY))
        path.setLineDash([6, 4], count: 2, phase: 0)
        path.lineWidth = 1
        UIColor.label.withAlphaComponent(0.7).setStroke()
        path.stroke()
    }

    private func requestRedraw() {
        redrawRequests += 1
        setNeedsDisplay()
    }
}

private final class KeyboardTargetHeightGuideDisplayLinkProxy: NSObject {
    weak var view: KeyboardTargetHeightGuideView?
    @objc func tick() { view?.displayTick() }
}

/// 虚线目标线 + 拖动把手，是**同一个视图里的两笔**：同一个 Y、同生同灭，
/// 因此永不分离，也不可能只有其中一个留在屏幕上。视图挂在窗口层（页面外），
/// 触摸只在自己的 44 点带状区域内命中，其余位置直接透传给页面。
final class KeyboardHeightDragIndicatorView: UIView {
    let guide = KeyboardTargetHeightGuideView()
    let handle = UIView()

    /// 目标键盘高度（自窗口底边向上）。拖动中由页面写入。
    var targetHeight: CGFloat = 0 {
        didSet { updateIndicator() }
    }

    /// 键盘上沿在窗口内的 Y；键盘不可见时为 `nil`。
    var keyboardTop: CGFloat? {
        didSet { updateIndicator() }
    }

    /// 键盘**自报**真实高度换算出来的键盘上沿。
    ///
    /// 键盘里的「重置」不触发系统 `keyboardWillChangeFrame`，系统 frame 会停在旧值；
    /// 自报高度是键盘当下的真实状态，指示器必须用它而不是旧 frame 来定上界，
    /// 否则重置到更矮的键盘后虚线会被钉在过期的键盘顶边上方。
    var reportedKeyboardTop: CGFloat? {
        didSet { updateIndicator() }
    }

    /// 键盘是否可见：不可见时虚线和把手一起隐藏。
    var isKeyboardVisible = false {
        didSet { applyVisibility() }
    }

    /// 拖动回传：只有竖直位移；写存储与通知由页面在抬手时统一处理。
    var onDragChanged: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?
    var onAccessibilityAdjust: ((Bool) -> Void)?

    private(set) var lastIndicatorY: CGFloat = 0

    static func hitHeight() -> CGFloat { max(44, KeyboardHeightGuideGeometry.handleHeight + 24) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isAccessibilityElement = true
        accessibilityLabel = KeyboardPreviewCopy.heightTitle
        accessibilityTraits.insert(.adjustable)
        guide.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        guide.frame = bounds
        addSubview(guide)
        handle.backgroundColor = .secondaryLabel
        handle.layer.cornerRadius = KeyboardHeightGuideGeometry.handleHeight / 2
        handle.layer.cornerCurve = .continuous
        handle.isUserInteractionEnabled = false
        addSubview(handle)
        isHidden = true
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guide.frame = bounds
        updateIndicator()
    }

    /// 触摸只在自己的带状区域命中；页面其余部分保持可交互。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden else { return false }
        // 命中带从把手顶部到虚线略下方：把手画在虚线上方，拖动仍以虚线为基准。
        let band = Self.hitHeight()
        let top = KeyboardHeightGuideGeometry.handleCenterY(lineY: lastIndicatorY) - band / 2
        return point.y >= top && point.y <= lastIndicatorY + 6
    }

    /// 把目标高度与键盘上沿换算成唯一的高度，再同步把手位置与虚线。
    func updateIndicator() {
        let y = KeyboardHeightGuideGeometry.indicatorY(
            windowHeight: bounds.height,
            targetHeight: targetHeight,
            keyboardTop: keyboardTop,
            reportedKeyboardTop: reportedKeyboardTop)
        lastIndicatorY = y
        guide.previewHeight = bounds.height - y
        let handleSize = CGSize(
            width: KeyboardHeightGuideGeometry.handleWidth, height: KeyboardHeightGuideGeometry.handleHeight)
        handle.bounds = CGRect(origin: .zero, size: handleSize)
        // 把手整个抬到虚线上方：虚线标记真实键盘顶，把手不压进键盘窗口。
        handle.center = CGPoint(
            x: bounds.midX, y: KeyboardHeightGuideGeometry.handleCenterY(lineY: y))
        applyVisibility()
    }

    func startAnimating() {
        guard isKeyboardVisible else { return }
        guide.start()
    }

    func stopAnimating() {
        guide.stop()
    }

    // MARK: - 拖动

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            dragChanged(translationY: recognizer.translation(in: self).y)
        case .ended, .cancelled, .failed:
            dragEnded()
        default:
            break
        }
    }

    /// 拖动中：只把竖直位移交回页面改草稿，一个字节都不写共享存储。
    func dragChanged(translationY: CGFloat) {
        guard isKeyboardVisible else { return }
        onDragChanged?(translationY)
    }

    /// 抬手：唯一允许写 App Group 并发 Darwin 通知的时刻。
    func dragEnded() {
        guard isKeyboardVisible else { return }
        onDragEnded?()
    }

    override func accessibilityIncrement() {
        guard isKeyboardVisible else { return }
        onAccessibilityAdjust?(true)
    }

    override func accessibilityDecrement() {
        guard isKeyboardVisible else { return }
        onAccessibilityAdjust?(false)
    }

    private func applyVisibility() {
        isHidden = !isKeyboardVisible
        isAccessibilityElement = isKeyboardVisible
        if isKeyboardVisible {
            startAnimating()
        } else {
            stopAnimating()
        }
    }
}

/// 把指示器挂到窗口层：SwiftUI 页面里的视图会被导航栏、安全区和滚动裁剪，
/// 只有窗口自身才能给出与键盘一致的屏幕坐标。必须直接加进窗口，否则会被
/// 页面的裁剪区域切掉一半。
struct KeyboardHeightDragIndicator: UIViewRepresentable {
    var targetHeight: CGFloat
    var keyboardFrame: CGRect?
    /// 键盘自报真实高度换算出的键盘上沿（窗口坐标）；键盘不可见或没有自报时为 `nil`。
    var reportedKeyboardTop: CGFloat?
    var onDragChanged: (CGFloat) -> Void
    var onDragEnded: () -> Void
    var onAccessibilityAdjust: (Bool) -> Void

    func makeUIView(context: Context) -> KeyboardHeightDragIndicatorAttachmentView {
        let view = KeyboardHeightDragIndicatorAttachmentView()
        view.indicator.onDragChanged = onDragChanged
        view.indicator.onDragEnded = onDragEnded
        view.indicator.onAccessibilityAdjust = onAccessibilityAdjust
        view.apply(targetHeight: targetHeight, keyboardFrame: keyboardFrame, reportedKeyboardTop: reportedKeyboardTop)
        return view
    }

    func updateUIView(_ uiView: KeyboardHeightDragIndicatorAttachmentView, context: Context) {
        uiView.indicator.onDragChanged = onDragChanged
        uiView.indicator.onDragEnded = onDragEnded
        uiView.indicator.onAccessibilityAdjust = onAccessibilityAdjust
        uiView.apply(
            targetHeight: targetHeight,
            keyboardFrame: keyboardFrame,
            reportedKeyboardTop: reportedKeyboardTop)
    }

    static func dismantleUIView(_ uiView: KeyboardHeightDragIndicatorAttachmentView, coordinator: ()) {
        uiView.detach()
    }
}

/// 挂载宿主：自己留在页面里（零尺寸、不可见、不吃触摸），只把指示器放进窗口。
final class KeyboardHeightDragIndicatorAttachmentView: UIView {
    let indicator = KeyboardHeightDragIndicatorView()
    private var targetHeight: CGFloat = 0
    private var keyboardFrame: CGRect?
    private var reportedKeyboardTop: CGFloat?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { detach() } else { attach() }
    }

    func apply(targetHeight: CGFloat, keyboardFrame: CGRect?, reportedKeyboardTop: CGFloat? = nil) {
        self.targetHeight = targetHeight
        self.keyboardFrame = keyboardFrame
        self.reportedKeyboardTop = reportedKeyboardTop
        sync()
    }

    func detach() {
        indicator.stopAnimating()
        indicator.removeFromSuperview()
    }

    private func attach() {
        guard let window, indicator.superview !== window else { return }
        indicator.frame = window.bounds
        window.addSubview(indicator)
        sync()
    }

    private func sync() {
        guard let window else { return }
        if indicator.superview !== window {
            indicator.frame = window.bounds
            window.addSubview(indicator)
        }
        indicator.frame = window.bounds
        // 键盘通知里的 frame 是屏幕坐标，先换算到窗口；窗口不可用时退回窗口坐标。
        let top = keyboardFrame.map { rect -> CGFloat in
            guard let scene = window.windowScene else { return window.convert(rect, from: nil).minY }
            return scene.coordinateSpace.convert(rect, to: window).minY
        }
        let visible = top.map { $0.isFinite && $0 > 0 && $0 < window.bounds.height - 1 } ?? false
        indicator.keyboardTop = visible ? top : nil
        indicator.reportedKeyboardTop = visible ? reportedKeyboardTop : nil
        indicator.targetHeight = targetHeight
        indicator.isKeyboardVisible = visible
    }
}
