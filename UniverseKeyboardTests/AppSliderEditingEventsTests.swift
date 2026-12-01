import SwiftUI
import UIKit
import XCTest

@testable import Universe_Keyboard

/// PB-FIX-SLIDER-HAPTIC-001：`AppSlider` 编辑生命周期事件注册契约。
///
/// 根因（PB-DIAG-SLIDER-HAPTIC-001，判定 A）：`makeUIView` 把 `editingBegan`
/// 注册在 `.editingDidBegin`、`editingEnded` 注册在
/// `[.editingDidEnd, .editingDidEndOnExit]`——这三个都是 `UITextField` 的编辑
/// 生命周期事件，`UISlider` 从不发送，因此 `onEditingChanged(false)` 永不触发，
/// `commitIntensity` 永不执行，松手完成震动从未发出。
///
/// 本套测试用真实的 `UIHostingController` 驱动 `makeUIView`，再对宿主内嵌的
/// `UISlider` 调用 `sendActions(for:)` 直接派发控制事件：
/// - 触摸族（`.touchDown` / `.touchUpInside` / `.touchUpOutside` / `.touchCancel`）
///   才是 `UISlider` 拖动开始/结束的真实事件，必须触发编辑回调。
/// - 文本编辑族（`.editingDidEnd` / `.editingDidEndOnExit`）必须**不再**触发，
///   以锁死本次修复（回归到旧注册即变红）。
final class AppSliderEditingEventsTests: XCTestCase {
    /// 记录 `onEditingChanged` 的调用序列。
    @MainActor
    final class EditingRecorder {
        var events: [Bool] = []
    }

    /// 被测装配：真实 SwiftUI 渲染出的 `UISlider` + 绑定存储 + 回调记录。
    @MainActor
    struct Harness {
        let slider: UISlider
        let store: Store
        let recorder: EditingRecorder
        /// 保留宿主控制器与窗口，避免视图树在断言前被释放，也保证
        /// `makeUIView` 真的被 SwiftUI 调用（未上屏的 hosting 视图不会创建
        /// representable 的 UIView）。
        let controller: UIHostingController<AnyView>
        let window: UIWindow
    }

    @MainActor
    final class Store {
        var value: Double = 0
    }

    /// 用真实窗口承载 `UIHostingController` 渲染 `AppSlider`，返回其内部真实的
    /// `UISlider`。`step` 默认 0.1，便于核对「松手收整到 step」的落定语义。
    @MainActor
    private func makeHarness(step: Double = 0.1) -> Harness {
        let store = Store()
        let recorder = EditingRecorder()
        let binding = Binding<Double>(
            get: { store.value },
            set: { store.value = $0 })
        let view = AppSlider(
            value: binding,
            in: 0...1,
            step: step,
            onEditingChanged: { recorder.events.append($0) }
        )
        .frame(width: 240, height: AppSliderHost.rowHeight)
        let controller = UIHostingController(rootView: AnyView(view))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 240, height: AppSliderHost.rowHeight))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        // SwiftUI 仅在视图真正上屏后才创建 representable 的 UIView，
        // 故必须先挂进窗口再强制布局。
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        guard let slider = Self.firstSlider(in: controller.view) else {
            XCTFail("AppSlider 未在宿主视图树内挂出 UISlider——makeUIView 未被调用")
            // 无法取到控件时用游离实例让后续断言以「无回调」失败而非崩溃。
            return Harness(
                slider: UISlider(), store: store, recorder: recorder,
                controller: controller, window: window)
        }
        return Harness(
            slider: slider, store: store, recorder: recorder,
            controller: controller, window: window)
    }

    @MainActor
    private static func firstSlider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider { return slider }
        for sub in view.subviews {
            if let found = firstSlider(in: sub) { return found }
        }
        return nil
    }

    // MARK: - 红→绿主线：触摸族必须触发编辑结束

    /// 拖动后抬指（`.touchUpInside`）：`onEditingChanged(false)` 恰好一次。
    @MainActor
    func testTouchUpInsideFiresEditingEndedFalse() {
        let h = makeHarness()
        h.slider.value = 0.37
        h.slider.sendActions(for: .touchUpInside)
        XCTAssertEqual(h.recorder.events, [false], ".touchUpInside 必须触发一次 onEditingChanged(false)")
    }

    /// 拖出控件边界后抬指（`.touchUpOutside`）：`onEditingChanged(false)` 恰好一次。
    @MainActor
    func testTouchUpOutsideFiresEditingEndedFalse() {
        let h = makeHarness()
        h.slider.value = 0.37
        h.slider.sendActions(for: .touchUpOutside)
        XCTAssertEqual(h.recorder.events, [false], ".touchUpOutside 必须触发一次 onEditingChanged(false)")
    }

    /// 系统打断手势（`.touchCancel`）：仍按「交互已结束」落定并回调。
    @MainActor
    func testTouchCancelFiresEditingEndedFalse() {
        let h = makeHarness()
        h.slider.value = 0.37
        h.slider.sendActions(for: .touchCancel)
        XCTAssertEqual(h.recorder.events, [false], ".touchCancel 必须触发一次 onEditingChanged(false)")
    }

    /// 按下（`.touchDown`）：`onEditingChanged(true)` 恰好一次。
    @MainActor
    func testTouchDownFiresEditingBeganTrue() {
        let h = makeHarness()
        h.slider.sendActions(for: .touchDown)
        XCTAssertEqual(h.recorder.events, [true], ".touchDown 必须触发一次 onEditingChanged(true)")
    }

    // MARK: - 回归锁：文本编辑族不得再触发

    /// `.editingDidEnd` 是 `UITextField` 的事件，`UISlider` 不发；即使被直接派发
    /// 也不得再触发编辑结束回调（否则说明旧注册又回来了）。
    @MainActor
    func testEditingDidEndDoesNotFireEditingEnded() {
        let h = makeHarness()
        h.slider.value = 0.37
        h.slider.sendActions(for: .editingDidEnd)
        XCTAssertEqual(h.recorder.events, [], ".editingDidEnd 不得触发 onEditingChanged")
    }

    /// `.editingDidEndOnExit` / `.editingDidBegin` 同样不得再触发（锁死旧注册）。
    @MainActor
    func testTextFieldEditingEventsDoNotFireEditingCallbacks() {
        let h = makeHarness()
        h.slider.sendActions(for: .editingDidBegin)
        h.slider.sendActions(for: .editingDidEndOnExit)
        XCTAssertEqual(h.recorder.events, [], "UITextField 编辑事件不得触发 onEditingChanged")
    }

    // MARK: - 既有语义保持：valueChanged 与 step 收整

    /// `valueChanged` 注册保持不变：改值即写回绑定，且不产生编辑回调。
    @MainActor
    func testValueChangedStillWritesBindingWithoutEditingCallback() {
        let h = makeHarness(step: 0)
        h.slider.value = 0.62
        h.slider.sendActions(for: .valueChanged)
        XCTAssertEqual(h.store.value, 0.62, accuracy: 0.0001)
        XCTAssertEqual(h.recorder.events, [], "valueChanged 不应产生编辑回调")
    }

    /// 松手时把停留位置按 `step` 收整后写回（「结束才落定」手感不变）。
    @MainActor
    func testEditingEndedSnapsValueToStep() {
        let h = makeHarness(step: 0.25)
        h.slider.value = 0.61
        h.slider.sendActions(for: .touchUpInside)
        XCTAssertEqual(h.store.value, 0.5, accuracy: 0.0001, "松手须收整到最近的 step 网格")
        XCTAssertEqual(h.recorder.events, [false])
    }
}
