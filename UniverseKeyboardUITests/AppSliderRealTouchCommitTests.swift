import XCTest

/// Exercises real touch completion, which direct `sendActions(for:)` cannot verify.
/// Each gesture must add a diagnostic event relative to its preceding baseline.
@MainActor
final class AppSliderRealTouchCommitTests: XCTestCase {
    private let commitEventCode = "haptic.completion_commit"

    func testRealDragAndTapReleaseEmitCompletionCommit() {
        let app = XCUIApplication()
        app.launch()
        dismissWelcomeIfNeeded(in: app)

        // Enable logging before observing the baseline.
        openDiagnostics(in: app)
        let loggingSwitch = app.switches
            .containing(NSPredicate(format: "label CONTAINS %@", "记录诊断数据"))
            .firstMatch
        ensureSwitchOn(loggingSwitch, label: "记录诊断数据", in: app)

        backToSettingsRoot(in: app)
        let countBeforeTap = commitLineCount(in: app)

        // The intensity slider is disabled while haptics are off.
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

        // A tap on the thumb should complete even without a value change.
        let thumb = slider.coordinate(
            withNormalizedOffset: CGVector(dx: clampedRatio(from: before), dy: 0.5))
        thumb.tap()
        let countAfterTap = commitLineCount(in: app)
        XCTAssertTrue(
            hasNewCommit(before: countBeforeTap, after: countAfterTap),
            """
            轻点拇指抬指后诊断日志缺少 \(commitEventCode)。
            说明 AppSlider 的结束回调没有被触摸事件触发（onEditingChanged(false) 未执行），
            即承诺的「抬指即落定」不成立。
            \(app.debugDescription)
            """)

        // Drag the thumb to the opposite side before releasing it.
        backToSettingsRoot(in: app)
        openFeedback(in: app)
        slider = requireSlider(in: app)
        dragSlider(slider)

        let after = slider.value as? String ?? "unknown"
        // Verify that the gesture reached the control.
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

    func testHistoricalEventsDoNotSatisfyTapAssertion() {
        XCTAssertFalse(hasNewCommit(before: 3, after: 3))
        XCTAssertTrue(hasNewCommit(before: 3, after: 4))
    }

    /// Controlled integration proof for event attribution: historical commit
    /// records remain present, the callback fixture suppresses the tap commit,
    /// and the production tap assertion must fail rather than accept history.
    func testTapAssertionFailsWhenCompletionCallbackSuppressed() {
        let app = XCUIApplication()
        app.launch()
        dismissWelcomeIfNeeded(in: app)

        backToSettingsRoot(in: app)
        openFeedback(in: app)
        let hapticSwitch = app.switches
            .containing(NSPredicate(format: "label CONTAINS %@", "按键震动"))
            .firstMatch
        ensureSwitchOn(hapticSwitch, label: "按键震动", in: app)

        // Produce a real completion event through the production callback so
        // the relaunch contains matching historical evidence.
        let initialSlider = requireSlider(in: app)
        dragSlider(initialSlider)
        let historicalCount = commitLineCount(in: app)
        XCTAssertGreaterThan(historicalCount, 0, "Fixture requires one historical commit event")

        // Relaunch with the DEBUG fixture enabled. The callback now returns
        // before commit diagnostics, while prior journal entries remain.
        app.terminate()
        app.launchArguments = ["--ui-test-suppress-haptic-commit-callback"]
        app.launch()
        dismissWelcomeIfNeeded(in: app)

        let countBeforeTap = commitLineCount(in: app)
        XCTAssertGreaterThanOrEqual(countBeforeTap, historicalCount)

        backToSettingsRoot(in: app)
        openFeedback(in: app)
        let slider = requireSlider(in: app)
        let value = slider.value as? String ?? "unknown"
        let thumb = slider.coordinate(
            withNormalizedOffset: CGVector(dx: clampedRatio(from: value), dy: 0.5))
        thumb.tap()
        let countAfterTap = commitLineCount(in: app)

        XCTExpectFailure("Historical events must not satisfy the tap assertion when the callback is absent") {
            XCTAssertTrue(
                hasNewCommit(before: countBeforeTap, after: countAfterTap),
                """
                Expected the tap attribution assertion to fail: matching historical events \
                were present (\(countBeforeTap)) but the suppressed callback emitted no \
                new \(self.commitEventCode) record.
                """)
        }
    }

    private func hasNewCommit(before: Int, after: Int) -> Bool {
        after > before
    }

    // MARK: - Gestures

    /// Parse a percentage as a normalized ratio.
    private func normalizedRatio(from value: String) -> Double? {
        guard value.hasSuffix("%"), let percent = Int(value.dropLast()) else { return nil }
        return min(max(Double(percent) / 100.0, 0.0), 1.0)
    }

    /// Keep the touch point inside the thumb at either end of the track.
    private func clampedRatio(from value: String) -> Double {
        min(max(normalizedRatio(from: value) ?? 0.5, 0.04), 0.96)
    }

    /// Drag slowly from the thumb, retrying once if the simulator misses the gesture.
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

    // MARK: - Reading

    /// Count rendered commit events on the diagnostics log page.
    private func commitLineCount(in app: XCUIApplication) -> Int {
        openDiagnosticsLog(in: app)
        waitForLogLoad(in: app)
        for _ in 0..<4 { app.swipeDown() }  // Return to the newest records.
        return app.staticTexts
            .containing(NSPredicate(format: "label CONTAINS %@", commitEventCode))
            .count
    }

    // MARK: - Navigation

    private func dismissWelcomeIfNeeded(in app: XCUIApplication) {
        let deferButton = app.buttons["稍后再说"]
        if deferButton.waitForExistence(timeout: 3) { deferButton.tap() }
    }

    private func goBack(in app: XCUIApplication) {
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "找不到返回按钮\n\(app.debugDescription)")
        back.tap()
    }

    /// Return to the settings root.
    private func backToSettingsRoot(in app: XCUIApplication) {
        app.tabBars.buttons["设置"].tap()
        for _ in 0..<4 {
            if app.buttons.containing(.staticText, identifier: "键盘反馈").firstMatch.exists { return }
            let back = app.navigationBars.buttons.firstMatch
            guard back.exists, back.isHittable else { break }
            back.tap()
        }
    }

    /// Scroll a settings row into view before tapping it.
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

    /// Tap the switch control at the right edge, not the row label.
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

    /// Navigate from diagnostics settings to the log page.
    private func openDiagnosticsLog(in app: XCUIApplication) {
        openDiagnostics(in: app)
        tapRow(containing: "查看记录", in: app)
        XCTAssertTrue(
            app.navigationBars["键盘诊断"].waitForExistence(timeout: 10),
            "未进入「键盘诊断」日志页\n\(app.debugDescription)")
    }

    /// Wait for asynchronous loading without flooding accessibility snapshots.
    private func waitForLogLoad(in app: XCUIApplication, timeout: TimeInterval = 45) {
        // The loading subtitle is more stable than the composite accessibility label.
        let loading = app.staticTexts
            .containing(NSPredicate(format: "label CONTAINS %@", "正在读取本地记录"))
            .firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !loading.exists { return }
            Thread.sleep(forTimeInterval: 1.0)
        }
        XCTFail("Diagnostic log did not finish loading")
    }
}
