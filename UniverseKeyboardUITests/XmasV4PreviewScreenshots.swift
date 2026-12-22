import XCTest

/// XMAS-SKIN-SIM-PREVIEW-003：圣诞 v4 概念的逐屏取样夹具（临时，用完即删）。
///
/// 只干一件事：把要跟概念稿对照的屏幕一屏一张图存下来，交给人眼比对。
/// 因此整个流程**只读**——不写 App Group、不切换输入方案、不部署、不动词典。
///
/// - 节日外观靠启动环境变量 `XMAS_PREVIEW_FORCED=1` 强制（DEBUG 构建才认）；
/// - 键盘的「26 键 / 九宫格」用设置页自带的预览分段控件切换，
///   那个控件只写 `keyboard_settings_preview_layout`，离开页面就清掉，
///   不会碰真正的 `keyboard_layout_style`。
///
/// 深色模式由外部 `simctl ui … appearance dark` 控制，同一份用例跑两遍即可。
@MainActor
final class XmasV4PreviewScreenshots: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        // 一屏拍不成也要把后面的拍完，别让中间一次导航失败拖垮整轮取样。
        continueAfterFailure = true
    }

    func testCaptureSeasonalScreens() {
        app = XCUIApplication()
        app.launchEnvironment["XMAS_PREVIEW_FORCED"] = "1"
        app.launch()
        dismissWelcomeIfNeeded()

        // MARK: 主界面三个标签

        capture("01-home")

        tapTab("搜索")
        capture("02-search")

        tapTab("设置")
        capture("03-settings-root")

        // MARK: 打字习惯组

        openLink("剪贴板、联想与符号")
        capture("04-settings-clipboard")
        goBack()

        openLink("键盘布局")
        capture("05-settings-layout")
        goBack()

        openLink("键盘反馈")
        capture("06-settings-feedback")
        goBack()

        openLink("键盘外观")
        capture("07-keyboard-appearance-hub")

        openLink("键盘高度")
        waitForKeyboard()
        capture("08-keyboard-height-preview")
        goBack()

        openLink("候选字大小与字符键样式")
        waitForKeyboard()
        capture("09-keyboard-26key")
        selectKeyboardPreviewLayout("九宫格")
        capture("10-keyboard-nine-grid")
        selectKeyboardPreviewLayout("26 键")
        goBack()
        goBack()

        // MARK: 输入方案 / 数据与工具组

        openLink("RIME 方案设置")
        capture("11-settings-rime-schemes")
        goBack()

        openLink("用户词典")
        capture("12-settings-user-dictionary")
        goBack()

        openLink("输入洞察")
        capture("13-settings-typing-insight")
        goBack()

        // MARK: 通用组

        openLink("显示与外观")
        capture("14-settings-display-appearance")
        goBack()

        openLink("关于")
        capture("15-settings-about")
        goBack()

        XCTAssertTrue(app.tabBars.buttons["首页"].exists, "取样结束时应当还停在设置页根级")
    }

    /// 只拍键盘两屏。拆成独立用例是因为键盘要反复调，单独重跑不用等全量导航。
    func testCaptureKeyboardLayouts() {
        app = XCUIApplication()
        app.launchEnvironment["XMAS_PREVIEW_FORCED"] = "1"
        app.launch()
        dismissWelcomeIfNeeded()

        tapTab("设置")
        openLink("键盘外观")
        openLink("候选字大小与字符键样式")
        waitForKeyboard()
        capture("k1-keyboard-26key")
        selectKeyboardPreviewLayout("九宫格")
        waitForKeyboard()
        capture("k2-keyboard-nine-grid")
    }

    // MARK: - 截图

    /// 整屏截图。用 `XCUIScreen` 而不是 `app.screenshot()`：
    /// 键盘是另一个进程的窗口，只有整屏截图才把它一起拍进去。
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: - 导航

    private func dismissWelcomeIfNeeded() {
        let deferButton = app.buttons["稍后再说"]
        if deferButton.waitForExistence(timeout: 3) {
            deferButton.tap()
        }
    }

    private func tapTab(_ title: String) {
        let tab = app.tabBars.buttons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "找不到标签页：\(title)")
        tab.tap()
    }

    /// 当前页里找一条设置项并点进去。设置项是带静态文本标题的 Button，
    /// 列表可能已经滚下去，所以先回到顶部再往下找。
    private func openLink(_ title: String) {
        let link = app.buttons.containing(.staticText, identifier: title).firstMatch
        if link.exists, link.isHittable {
            link.tap()
            return
        }
        scrollToTop()
        for _ in 0..<10 {
            if link.exists, link.isHittable {
                link.tap()
                return
            }
            app.swipeUp()
        }
        XCTFail("设置页里找不到可点的条目：\(title)")
    }

    private func scrollToTop() {
        for _ in 0..<6 {
            app.swipeDown()
        }
    }

    /// 返回上一级。导航栏最左边的按钮永远是返回。
    private func goBack() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists, back.isHittable {
            back.tap()
        } else {
            // 没有返回按钮时用系统返回手势兜底。
            app.swipeRight()
        }
    }

    // MARK: - 键盘预览

    /// 预览键盘由隐藏输入宿主唤起，等它真的出现在屏幕上再截图。
    /// 等不到也不判失败：这一轮的主要产物是页面本身；
    /// 键盘两屏由 `testCaptureKeyboardLayouts` 专门负责，那里才会断言。
    private func waitForKeyboard() {
        if !app.keys.firstMatch.waitForExistence(timeout: 6) {
            // 宿主输入框偶尔会失去焦点，页面自带的按钮能重新唤起预览键盘。
            let reopen = app.buttons["重新打开预览键盘"]
            if reopen.exists, reopen.isHittable {
                reopen.tap()
                _ = app.keys.firstMatch.waitForExistence(timeout: 8)
            }
        }
        selectUniverseKeyboardIfNeeded()
        // 键盘有出现动画，多给一点时间再拍，避免拍到半透明过渡帧。
        Thread.sleep(forTimeInterval: 1.2)
    }

    /// 尽量把当前键盘换成 Universe Keyboard，判据是空格键上的「拼音」。
    ///
    /// 为什么用「拼音」而不是别的：Universe 键盘的空格键标题就是「拼音」，
    /// 而 Apple 中文键盘写的是「空格」、还带一个听写麦克风键，一眼能分开。
    /// 也不去查扩展的窗口——第三方键盘的界面在扩展自己的进程里，
    /// 主 App 的辅助功能树根本看不到，查了只会永远落空。
    private func selectUniverseKeyboardIfNeeded(maxAttempts: Int = 3) {
        for _ in 0..<maxAttempts {
            if app.buttons["拼音"].exists { return }
            // 第一次按地球键，系统会弹「Quickly Change Keyboards」教学页，先关掉。
            dismissKeyboardEducationIfNeeded()
            tapGlobeOnce()
            Thread.sleep(forTimeInterval: 1.8)
        }
        dismissKeyboardEducationIfNeeded()
    }

    /// 地球键。系统给它的辅助功能名字是「下一个键盘」，值里写着当前键盘名。
    /// 它不在 `app.keyboards` 的框里（在键盘底栏），只能按名字找。
    private func globeButton() -> XCUIElement? {
        for label in ["下一个键盘", "下一键盘", "Next keyboard"] {
            let button = app.buttons[label]
            if button.exists, button.isHittable { return button }
        }
        return nil
    }

    private func dismissKeyboardEducationIfNeeded() {
        for label in ["Continue", "继续", "好", "OK"] {
            let button = app.buttons[label]
            if button.exists, button.isHittable {
                button.tap()
                Thread.sleep(forTimeInterval: 1.0)
                return
            }
        }
    }

    /// 单击地球键，在系统键盘之间轮换一格。
    private func tapGlobeOnce() {
        if let globe = globeButton() {
            globe.tap()
            return
        }
        // 兜底：地球键固定在整个屏幕左下角（键盘底栏最左）。
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 42, dy: app.frame.height - 34))
            .tap()
    }

    private func selectKeyboardPreviewLayout(_ title: String) {
        let segment = app.segmentedControls.buttons[title]
        if segment.waitForExistence(timeout: 5) {
            segment.tap()
        } else {
            XCTFail("找不到预览键盘的布局分段控件：\(title)")
        }
        // 换版式要重建整个键盘，等重建完成再截图。
        Thread.sleep(forTimeInterval: 2.0)
    }
}
