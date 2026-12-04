import SwiftUI
import UIKit

/// 目标键盘顶边的位置只按屏幕绝对坐标计算：从窗口底边向上 `previewHeight`。
///
/// 不参考安全区、导航栏或自身 frame 的来源——预览高度本身就是“离屏幕底边多高”，
/// 所以虚线也必须以窗口（= 屏幕）底边为基准，否则会和真实键盘错开一段安全区。
enum KeyboardHeightGuideGeometry {
    static func lineY(viewHeight: CGFloat, previewHeight: CGFloat) -> CGFloat {
        guard viewHeight.isFinite, viewHeight > 0, previewHeight.isFinite else { return 0 }
        return min(max(viewHeight - previewHeight, 0), viewHeight)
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

/// 把目标线挂到窗口层：SwiftUI 页面里的视图会被导航栏、安全区和滚动裁剪，
/// 只有窗口自身才能给出与键盘一致的屏幕坐标。自身保持透明、不参与命中测试。
struct KeyboardTargetHeightGuide: UIViewRepresentable {
    var isActive: Bool
    var previewHeight: CGFloat

    func makeUIView(context: Context) -> KeyboardTargetHeightGuideAttachmentView {
        let view = KeyboardTargetHeightGuideAttachmentView()
        view.guide.previewHeight = previewHeight
        view.isActive = isActive
        return view
    }

    func updateUIView(_ uiView: KeyboardTargetHeightGuideAttachmentView, context: Context) {
        uiView.guide.previewHeight = previewHeight
        uiView.isActive = isActive
    }

    static func dismantleUIView(_ uiView: KeyboardTargetHeightGuideAttachmentView, coordinator: ()) {
        uiView.detach()
    }
}

final class KeyboardTargetHeightGuideAttachmentView: UIView {
    let guide = KeyboardTargetHeightGuideView()

    var isActive = false {
        didSet { synchronizeLink() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        guide.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        guide.frame = .zero
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { detach() } else { attach() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let window { guide.frame = window.bounds }
    }

    private func attach() {
        guard let window, guide.superview !== window else { return }
        guide.frame = window.bounds
        window.addSubview(guide)
        synchronizeLink()
    }

    private func synchronizeLink() {
        if isActive, window != nil {
            guide.start()
        } else {
            guide.stop()
        }
    }

    func detach() {
        guide.stop()
        guide.removeFromSuperview()
    }
}
