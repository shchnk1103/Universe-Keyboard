import XCTest

/// PB-FIX-SLIDER-HAPTIC-001 的验收盲区补强：真实触摸 → 抬指 → 完成提交。
///
/// 为什么需要它：`AppSliderEditingEventsTests` 用 `sendActions(for:)` 直接派发
/// 控制事件，只能证明「注册表接线正确」，**证明不了控件真的会发这个事件**。
/// 那次缺陷恰恰是「注册了一个 UISlider 永不发出的事件族」——正是
/// `sendActions` 测不到的那一类。
///
/// 本用例对「强度」滑轨做两种真实手势，再读诊断日志里由 `commitIntensity`
/// 写入的事件来判定结束回调有没有跑：
/// 1. 轻点拇指后抬指（值不变）——触摸结束也必须落定一次；
/// 2. 按住拇指拖到轨道另一侧后抬指（值改变）。
///
/// 因此能区分两个构建：
/// - 父提交（`.editingDidEnd` 注册）：手势改变数值，但日志里没有任何
///   `haptic.completion_commit`；
/// - 修复提交（触摸事件族）：两次手势各写入一条。
///
/// 运行前提（见包内说明）：必须**从干净安装开始**跑，
/// `xcrun simctl uninstall <device> com.DoubleShy0N.Universe-Keyboard` 之后执行，
/// 否则历史事件会干扰计数；也**不要**用「清空日志」代替——清空会留下 reclaimed
/// 段，读取器会在残留段上长期停在「正在加载诊断日志」。
@MainActor
final class AppSliderRealTouchCommitTests: XCTestCase {
    private let commitEventCode = "haptic.completion_commit"

    func testRealDragAndTapReleaseEmitCompletionCommit() {
        let app = XCUIApplication()
        app.launch()
        dismissWelcomeIfNeeded(in: app)

        // 1. 开启诊断记录。日志默认关闭（`logging_enabled` 缺省 false），
        //    关闭时写入器直接丢弃事件，任何断言都会假绿。
        openDiagnostics(in: app)
        let loggingSwitch = app.switches
            .containing(NSPredicate(format: "label CONTAINS %@", "记录诊断数据"))
            .firstMatch
        ensureSwitchOn(loggingSwitch, label: "记录诊断数据", in: app)

        // 2. 回到设置根，进入「键盘反馈」。强度滑轨在「按键震动」关闭时是
        //    disabled 的（触摸收不到），所以必须先确保总开关打开。
        backToSettingsRoot(in: app)
        openFeedback(in: app)
        let hapticSwitch = app.switches
            .containing(NSPredicate(format: "label CONTAINS %@", "按键震动"))
            .firstMatch
        ensureSwitchOn(hapticSwitch, label: "按键震动", in: app)

        var slider = requireSlider(in: app)
        let before = slider.value as? String ?? "unknown"
        guard normalizedRatio(from: before) != nil else {
            XCTFail("无法解析强度数值：\(before)")
            return
        }

        // 3. 第一种手势：轻点拇指后抬指，数值不变。
        //    UISlider 的 touchDown → touchUpInside 仍会走一次结束回调，
        //    修复提交因此会落定一次；父提交注册的 `.editingDidEnd` 从不触发。
        let thumb = slider.coordinate(
            withNormalizedOffset: CGVector(dx: clampedRatio(from: before), dy: 0.5))
        thumb.tap()
        let countAfterTap = commitLineCount(in: app)
        XCTAssertGreaterThanOrEqual(
            countAfterTap, 1,
            """
            轻点拇指抬指后诊断日志缺少 \(commitEventCode)。
            说明 AppSlider 的结束回调没有被触摸事件触发（onEditingChanged(false) 未执行），
            即承诺的「抬指即落定」不成立。
            \(app.debugDescription)
            """)

        // 4. 第二种手势：按住拇指慢速拖到轨道另一侧后抬指。
        backToSettingsRoot(in: app)
        openFeedback(in: app)
        slider = requireSlider(in: app)
        dragSlider(slider)

        let after = slider.value as? String ?? "unknown"
        // 先证明触摸真的送达了控件：否则后面的红是「没拖到」，不是缺陷。
        XCTAssertNotEqual(
            after, before,
            "真实拖拽必须改变强度（before=\(before) after=\(after)）——不变说明触摸没送达 UISlider")

        let countAfterDrag = commitLineCount(in: app)
        XCTAssertGreaterThan(
            countAfterDrag, countAfterTap,
            """
            拖拽抬指后 \(commitEventCode) 的数量没有增加（tap=\(countAfterTap) drag=\(countAfterDrag)）。
            强度从 \(before) 变成 \(after) 说明触摸送达了控件，但结束回调没有落定。
            \(app.debugDescription)
            """)
    }

    // MARK: - 手势

    /// 把 "65%" 解析成 0.65；无法解析时返回 nil。
    private func normalizedRatio(from value: String) -> Double? {
        guard value.hasSuffix("%"), let percent = Int(value.dropLast()) else { return nil }
        return min(max(Double(percent) / 100.0, 0.0), 1.0)
    }

    /// 拇指中心在两端会向内缩进约半个拇指宽，归一化 0.0 / 1.0 落在控件外面，
    /// 所以按压点要夹到 [0.04, 0.96]。
    private func clampedRatio(from value: String) -> Double {
        min(max(normalizedRatio(from: value) ?? 0.5, 0.04), 0.96)
    }

    /// 真实触摸拖拽：从拇指当前位置起手（保证 `beginTracking` 进入控件内部），
    /// 慢速拖到轨道另一侧，模拟手指而不是瞬移。
    /// 手势偶发不生效（模拟器触摸投递抖动），因此允许重试一次。
    private func dragSlider(_ slider: XCUIElement) {
        let initial = slider.value as? String ?? "unknown"
        for _ in 0..<2 {
            let current = clampedRatio(from: slider.value as? String ?? "")
            let target = current >= 0.5 ? current - 0.45 : current + 0.45
            let targetRatio = min(max(target, 0.04), 0.96)
            slider.coordinate(withNormalizedOffset: CGVector(dx: current, dy: 0.5))
                .press(
                    forDuration: 0.6,
                    thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: targetRatio, dy: 0.5)),
                    withVelocity: .slow,
                    thenHoldForDuration: 0.2)
            if (slider.value as? String ?? "unknown") != initial { return }
        }
    }

    private func requireSlider(in app: XCUIApplication) -> XCUIElement {
        let slider = app.sliders["强度"].firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 10), app.debugDescription)
        scrollIntoView(slider, in: app)
        XCTAssertTrue(slider.isEnabled, "强度滑轨应可用（按键震动已打开）\n\(app.debugDescription)")
        XCTAssertTrue(slider.isHittable, "强度滑轨不可点击，触摸无法送达\n\(app.debugDescription)")
        return slider
    }

    // MARK: - 读数

    /// 打开日志页，数一数当前渲染出的 `haptic.completion_commit` 行数。
    ///
    /// 注意两个页面不是一回事：「诊断」是设置页（只有开关与分类），日志列表在它的
    /// 子页「键盘诊断」（入口行叫「查看记录」，带搜索框）。读错页面会永远看不到行。
    private func commitLineCount(in app: XCUIApplication) -> Int {
        openDiagnosticsLog(in: app)
        waitForLogLoad(in: app)
        for _ in 0..<4 { app.swipeDown() }  // 列表最新记录优先，回到顶部
        return app.staticTexts
            .containing(NSPredicate(format: "label CONTAINS %@", commitEventCode))
            .count
    }

    // MARK: - 导航

    private func dismissWelcomeIfNeeded(in app: XCUIApplication) {
        let deferButton = app.buttons["稍后再说"]
        if deferButton.waitForExistence(timeout: 3) { deferButton.tap() }
    }

    private func goBack(in app: XCUIApplication) {
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "找不到返回按钮\n\(app.debugDescription)")
        back.tap()
    }

    /// 逐级返回，直到设置根出现（根上才有「键盘反馈」这一行）。
    private func backToSettingsRoot(in app: XCUIApplication) {
        app.tabBars.buttons["设置"].tap()
        for _ in 0..<4 {
            if app.buttons.containing(.staticText, identifier: "键盘反馈").firstMatch.exists { return }
            let back = app.navigationBars.buttons.firstMatch
            guard back.exists, back.isHittable else { break }
            back.tap()
        }
    }

    /// 把某个按钮行滚动到可见后点击（设置列表按分组排列，需滚动）。
    private func tapRow(containing label: String, in app: XCUIApplication) {
        let row = app.buttons.containing(.staticText, identifier: label).firstMatch
        for _ in 0..<8 {
            if row.exists, row.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(row.exists && row.isHittable, "找不到可点击的行：\(label)\n\(app.debugDescription)")
        row.tap()
    }

    private func scrollIntoView(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if element.exists, element.isHittable { return }
            app.swipeUp()
        }
    }

    /// 打开一个 Form 开关。
    ///
    /// 注意：`Toggle` 在无障碍树里会暴露成「整行容器 + 右侧真实控件」两层，
    /// 点容器中央（文字区）不会切换，必须点行右端控件本体。
    private func ensureSwitchOn(_ row: XCUIElement, label: String, in app: XCUIApplication) {
        scrollIntoView(row, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "找不到开关：\(label)\n\(app.debugDescription)")
        if (row.value as? String) == "1" { return }
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(
            waitForValue("1", of: row),
            "开关未能打开：\(label)（当前值 \(String(describing: row.value))）")
    }

    private func waitForValue(_ expected: String, of element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if (element.value as? String) == expected { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return (element.value as? String) == expected
    }

    private func openFeedback(in app: XCUIApplication) {
        app.tabBars.buttons["设置"].tap()
        tapRow(containing: "键盘反馈", in: app)
        XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
    }

    private func openDiagnostics(in app: XCUIApplication) {
        app.tabBars.buttons["设置"].tap()
        tapRow(containing: "关于", in: app)
        tapRow(containing: "诊断", in: app)
        XCTAssertTrue(
            app.navigationBars["诊断"].waitForExistence(timeout: 10),
            "未进入诊断设置页\n\(app.debugDescription)")
    }

    /// 进入真正的日志页：设置 → 关于 → 诊断（设置）→ 查看记录 →「键盘诊断」。
    private func openDiagnosticsLog(in app: XCUIApplication) {
        openDiagnostics(in: app)
        tapRow(containing: "查看记录", in: app)
        XCTAssertTrue(
            app.navigationBars["键盘诊断"].waitForExistence(timeout: 10),
            "未进入「键盘诊断」日志页\n\(app.debugDescription)")
    }

    /// 等日志区离开加载态。读取是异步的，且不要做 AX 轮询风暴
    /// （高频快照会饿死主线程，反而让它更慢）。
    private func waitForLogLoad(in app: XCUIApplication, timeout: TimeInterval = 45) {
        // 加载态的确定性文案（组合元素里的副标题），比 accessibilityLabel 稳。
        let loading = app.staticTexts
            .containing(NSPredicate(format: "label CONTAINS %@", "正在读取本地记录"))
            .firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !loading.exists { return }
            Thread.sleep(forTimeInterval: 1.0)
        }
    }
}
