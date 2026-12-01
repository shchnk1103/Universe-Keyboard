import SwiftUI
import UIKit

/// 主 App 统一滑轨（PB-015-PR2-STYLE-COMPONENTS-001）。
///
/// 以 `UIViewRepresentable` 包装原生 `UISlider`（隐藏系统轨道、贴黑白拇指、
/// 垫银色渐变轨底），完整保留原生拖动/点击、RTL 与 VoiceOver 语义；装饰银层
/// 仅是垫底视图，不进无障碍树。消费 `AppSilverToken` 三层：轨底 `sliderTrack`
/// （顶部亮银渐变）、轨底描边 `hairline`（0.5pt）、拖动高亮拇指描边
/// `activePill`（`Color(.label)` @ 25%）。浅/深自动成对；Reduce Transparency
/// 退化为纯实色；Increase Contrast 切换 `opaqueSeparator`。
///
/// 数值按 `step` 取整（`step ≤ 0` 表示连续）。`onEditingChanged` 语义与原生
/// `Slider` 一致：拖动开始/结束时回调。
///
/// 非泛型具体类型（r3）：泛型类型内嵌 `@objc` `NSObject` 子类 `Coordinator`
/// 会触发 Xcode 26.6 Release Whole-Module Optimization (`-O`) 下的编译器
/// 静默崩溃（exit 65），故内部统一收敛为 `Binding<Double>` /
/// `ClosedRange<Double>`；对外保留泛型 `init` 经 `bridgedValue` 桥接，既有
/// 调用点零改动。
struct AppSlider: UIViewRepresentable {
    /// 桥接后的 Double 绑定：读取转 `Double`，写回按上游 `Number` 落定。
    /// 显式 internal 存储（SwiftUI/UIViewRepresentable 协议惯例会把
    /// `@Binding` 合成存储强制 private），供单测核对桥接语义。
    let bridgedValue: Binding<Double>
    let range: ClosedRange<Double>
    var step: Double = 0
    var onEditingChanged: (Bool) -> Void = { _ in }
    /// 传给 UISlider 的无障碍标签（原生 `Slider(label:)` 语义：不视觉展示）。
    var accessibilityLabel: String? = nil
    /// 显式数值播报文案；缺省由原生 UISlider 按百分比播报。
    var accessibilityValueText: String? = nil

    /// 当前值（转发 `bridgedValue`；Coordinator 经此写回上游绑定）。
    var value: Double {
        get { bridgedValue.wrappedValue }
        nonmutating set { bridgedValue.wrappedValue = newValue }
    }

    /// 对外完全兼容的泛型入口：任意 `BinaryFloatingPoint` 绑定桥接为
    /// 内部 `Binding<Double>`，调用点零改动。
    init<Number: BinaryFloatingPoint>(
        value: Binding<Number>,
        in range: ClosedRange<Number>,
        step: Double = 0,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        accessibilityLabel: String? = nil,
        accessibilityValueText: String? = nil
    ) {
        bridgedValue = Binding<Double>(
            get: { Double(value.wrappedValue) },
            set: { value.wrappedValue = Number($0) })
        self.range = Double(range.lowerBound)...Double(range.upperBound)
        self.step = step
        self.onEditingChanged = onEditingChanged
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityValueText = accessibilityValueText
    }

    // MARK: - Representable

    func makeUIView(context: Context) -> AppSliderHost {
        let host = AppSliderHost()
        let slider = host.slider
        slider.minimumTrackTintColor = .clear
        slider.maximumTrackTintColor = .clear
        slider.addTarget(
            context.coordinator, action: #selector(Coordinator.valueChanged),
            for: .valueChanged)
        // 拖动开始/结束必须接触摸事件族：`.editingDidBegin` / `.editingDidEnd`
        // / `.editingDidEndOnExit` 是 `UITextField` 的编辑生命周期事件，
        // `UISlider` 从不发送（PB-FIX-SLIDER-HAPTIC-001 根因）。旧注册导致
        // `onEditingChanged(false)` 永不触发 —— 松手后的强度落定与完成震动
        // 全部丢失。`UISlider` 的触摸交互走 `beginTracking`/`endTracking`，
        // 对应 `.touchDown` 与 `.touchUpInside`/`.touchUpOutside`/`.touchCancel`。
        // 这三条触摸结束事件与「值有没有变化」无关，故值未变的抬指也会落定一次。
        slider.addTarget(
            context.coordinator, action: #selector(Coordinator.editingBegan),
            for: .touchDown)
        slider.addTarget(
            context.coordinator, action: #selector(Coordinator.editingEnded),
            for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return host
    }

    func updateUIView(_ host: AppSliderHost, context: Context) {
        let slider = host.slider
        slider.minimumValue = 0
        slider.maximumValue = 1
        if !slider.isTracking {
            slider.value = Float(normalizedProgress)
        }
        slider.accessibilityLabel = accessibilityLabel
        slider.accessibilityValue = accessibilityValueText
        context.coordinator.parent = self
        host.refreshChrome()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: AppSlider

        init(parent: AppSlider) {
            self.parent = parent
        }

        @objc func valueChanged(_ sender: UISlider) {
            parent.value = AppSlider.mappedValue(
                fromNormalized: Double(sender.value),
                in: parent.range, step: parent.step)
        }

        @objc func editingBegan(_ sender: UISlider) {
            parent.onEditingChanged(true)
        }

        @objc func editingEnded(_ sender: UISlider) {
            // 结束时把停留位置按 step 收整并写回，保持与原生 Slider 相同的
            // 「结束才落定」手感（反馈强度即依赖此时机 commit）。
            // `.touchCancel`（系统打断手势）同样走这里：触点已离开拇指、交互
            // 已经结束，把已变更的值按 step 落定并通知调用方是正确行为。
            parent.value = AppSlider.mappedValue(
                fromNormalized: Double(sender.value),
                in: parent.range, step: parent.step)
            parent.onEditingChanged(false)
        }
    }

    // MARK: - 纯函数（供单测）

    private var normalizedProgress: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return (value - range.lowerBound) / span
    }

    /// 把 UISlider 的 0...1 进度映射为区间内按 `step` 取整的值。
    /// 静态纯函数、统一基于 `Double`（r3 去泛型化）：参数自给自足，兼容
    /// Xcode 26.6 / 27.2 的 Swift 6 严格并发（`nonisolated` 方法不得读
    /// `@MainActor` 实例属性）。
    nonisolated static func mappedValue(
        fromNormalized progress: Double, in range: ClosedRange<Double>, step: Double
    ) -> Double {
        let clamped = max(min(progress, 1), 0)
        let raw = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
        return rounded(raw, in: range, step: step)
    }

    nonisolated static func rounded(
        _ raw: Double, in range: ClosedRange<Double>, step: Double
    ) -> Double {
        guard step > 0 else { return min(max(raw, range.lowerBound), range.upperBound) }
        let stepped = (raw / step).rounded() * step
        return min(max(stepped, range.lowerBound), range.upperBound)
    }
}

/// `AppSlider` 的宿主视图：原生 `UISlider` + 垫底银轨装饰。
@MainActor
final class AppSliderHost: UIView {
    nonisolated static let thumbSize: CGFloat = 26
    nonisolated static let trackHeight: CGFloat = 6
    nonisolated static let rowHeight: CGFloat = 28

    let slider = UISlider()
    private let trackLayer = CAShapeLayer()
    private let outlineLayer = CAShapeLayer()
    private let gradientLayer = CAGradientLayer()

    /// 单测只读通道（PB-019 chrome 挂载契约），不构成公开 API。
    var chromeTrackLayer: CAShapeLayer { trackLayer }
    var chromeOutlineLayer: CAShapeLayer { outlineLayer }
    var chromeGradientLayer: CAGradientLayer { gradientLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        layer.addSublayer(trackLayer)
        layer.insertSublayer(gradientLayer, above: trackLayer)
        layer.addSublayer(outlineLayer)
        // CAShapeLayer.fillColor 默认不透明黑；outline 只承担 0.5pt hairline
        // 描边，不清空填充会渲染成实心黑条盖住银轨（PB-019 根因 1）。
        outlineLayer.fillColor = UIColor.clear.cgColor
        addSubview(slider)
        slider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            slider.leadingAnchor.constraint(equalTo: leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: trailingAnchor),
            slider.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
            (host: AppSliderHost, _: UITraitCollection) in
            host.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 固定行高：无 `intrinsicContentSize` 时 SwiftUI 会把 representable 塌缩
    /// 到 0 高——拇指溢出到说明文字、触摸区消失无法拖动（PB-019 根因 3）。
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.rowHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        slider.setThumbImage(
            AppSliderChrome.thumbImage(isDark: traitCollection.isDark), for: .normal)
        slider.setThumbImage(
            AppSliderChrome.thumbImage(isDark: traitCollection.isDark, highlighted: true),
            for: .highlighted)
        refreshChrome()
        let trackRect = CGRect(
            x: 0, y: bounds.midY - AppSliderChrome.trackHeight / 2,
            width: bounds.width, height: AppSliderChrome.trackHeight)
        let path = UIBezierPath(
            roundedRect: trackRect, cornerRadius: AppSliderChrome.trackHeight / 2)
        trackLayer.frame = bounds
        outlineLayer.frame = bounds
        gradientLayer.frame = bounds
        trackLayer.path = path.cgPath
        outlineLayer.path = path.cgPath
        outlineLayer.lineWidth = 0.5
    }

    /// 按 4 态（浅/深 × RT × IC）刷新银轨填充与描边。
    func refreshChrome() {
        let reduced = UIAccessibility.isReduceTransparencyEnabled
        let increased = traitCollection.accessibilityContrast == UIAccessibilityContrast.high
        let fill = AppSliderChrome.trackFill(
            reduceTransparency: reduced, increaseContrast: increased)
        let outline = AppSliderChrome.trackOutline(
            reduceTransparency: reduced, increaseContrast: increased)
        switch fill {
        case let .gradient(base, topLight):
            gradientLayer.isHidden = false
            gradientLayer.colors = [topLight.cgColor, base.cgColor]
            gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
            gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
            gradientLayer.mask = trackLayer
            trackLayer.fillColor = UIColor.white.cgColor
        case let .solid(color):
            gradientLayer.isHidden = true
            trackLayer.fillColor = color.cgColor
        }
        if case let .solid(outlineColor) = outline {
            outlineLayer.strokeColor = outlineColor.cgColor
        } else if case let .gradient(base, _) = outline {
            // hairline 正常态同样是渐变；0.5pt 描边以渐变 base 近似（差异不可辨）。
            outlineLayer.strokeColor = base.cgColor
        }
    }
}

/// `AppSlider` 的可测 chrome 解析（纯静态函数，先例 `AppActionButtonChrome`）。
enum AppSliderChrome {
    nonisolated static let thumbSize: CGFloat = 26
    nonisolated static let trackHeight: CGFloat = 6
    nonisolated static let rowHeight: CGFloat = 28

    /// 轨底填充：`sliderTrack` 层。
    nonisolated static func trackFill(
        reduceTransparency: Bool, increaseContrast: Bool
    ) -> AppSilverToken.Resolved {
        AppSilverToken.resolved(
            .sliderTrack, reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast)
    }

    /// 轨底 0.5pt 描边：`hairline` 层。
    nonisolated static func trackOutline(
        reduceTransparency: Bool, increaseContrast: Bool
    ) -> AppSilverToken.Resolved {
        AppSilverToken.resolved(
            .hairline, reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast)
    }

    /// 拖动高亮拇指描边：`activePill` 层。
    nonisolated static func activeThumbStroke(
        reduceTransparency: Bool, increaseContrast: Bool
    ) -> AppSilverToken.Resolved {
        AppSilverToken.resolved(
            .activePill, reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast)
    }

    /// 拇指色：`AppSwitchChrome` 黑白拇指对（浅色黑、深色白）。
    nonisolated static func thumbColor(isDark: Bool) -> UIColor {
        isDark ? .white : .black
    }

    /// 生成拇指贴图：黑/白圆形；高亮态加 1pt `activePill` 描边环。
    nonisolated static func thumbImage(isDark: Bool, highlighted: Bool = false) -> UIImage {
        let ring: CGFloat = highlighted ? 2 : 0
        let canvas = CGSize(width: thumbSize + ring * 2, height: thumbSize + ring * 2)
        let renderer = UIGraphicsImageRenderer(size: canvas)
        return renderer.image { _ in
            let circle = UIBezierPath(
                ovalIn: CGRect(x: ring, y: ring, width: thumbSize, height: thumbSize))
            thumbColor(isDark: isDark).setFill()
            circle.fill()
            if highlighted {
                if case let .solid(strokeColor) = activeThumbStroke(
                    reduceTransparency: false, increaseContrast: false)
                {
                    strokeColor.setStroke()
                }
                circle.lineWidth = 1
                circle.stroke()
            }
        }
    }
}

private extension UITraitCollection {
    var isDark: Bool { userInterfaceStyle == .dark }
}
