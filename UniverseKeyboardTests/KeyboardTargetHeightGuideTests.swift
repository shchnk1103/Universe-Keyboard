import KeyboardCore
import UIKit
import XCTest

@testable import Universe_Keyboard

/// 目标高度指示器的几何、渲染、拖动策略与显隐测试。全部观察真实视图行为，不读源码字符串。
@MainActor
final class KeyboardTargetHeightGuideTests: XCTestCase {
    func testLineIsMeasuredFromAbsoluteWindowBottom() {
        // 844 的屏幕、300 的目标高度 => 544，安全区不参与计算。
        XCTAssertEqual(KeyboardHeightGuideGeometry.lineY(viewHeight: 844, previewHeight: 300), 544)
        XCTAssertEqual(KeyboardHeightGuideGeometry.lineY(viewHeight: 844, previewHeight: 0), 844)
        XCTAssertEqual(KeyboardHeightGuideGeometry.lineY(viewHeight: 844, previewHeight: 900), 0)
        XCTAssertEqual(KeyboardHeightGuideGeometry.lineY(viewHeight: 844, previewHeight: .nan), 0)
    }

    /// 目标高度高于键盘当前高度时，指示器就画在真正的目标顶边，不被任何东西挪动。
    func testIndicatorSitsOnTargetEdgeWhenItIsAboveTheKeyboard() {
        XCTAssertEqual(
            KeyboardHeightGuideGeometry.indicatorY(windowHeight: 844, targetHeight: 300, keyboardTop: 594), 544)
        XCTAssertEqual(
            KeyboardHeightGuideGeometry.indicatorY(windowHeight: 844, targetHeight: 300, keyboardTop: nil), 544)
    }

    /// 目标高度低于键盘当前高度时，整条指示器停靠在键盘上方，绝不钻进键盘体里被盖住。
    func testIndicatorParksAboveKeyboardInsteadOfInsideIt() {
        let parked = KeyboardHeightGuideGeometry.indicatorY(
            windowHeight: 844, targetHeight: 200, keyboardTop: 594)
        XCTAssertEqual(parked, 594 - KeyboardHeightGuideGeometry.parkedInset)
        let handleBottom =
            KeyboardHeightGuideGeometry.handleCenterY(lineY: parked)
            + KeyboardHeightGuideGeometry.handleHeight / 2
        XCTAssertLessThan(handleBottom, 594, "整条把手都要落在键盘顶边上方，不能被键盘窗口切掉")
        XCTAssertGreaterThanOrEqual(
            KeyboardHeightGuideGeometry.indicatorY(
                windowHeight: 844, targetHeight: 10_000, keyboardTop: 594), 0)
    }

    func testGuideIsAttachedToWindowAtFullScreenCoordinatesAndNotInteractive() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }

        let attachment = KeyboardHeightDragIndicatorAttachmentView()
        attachment.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
        window.rootViewController?.view.addSubview(attachment)
        attachment.apply(targetHeight: 254, keyboardFrame: CGRect(x: 0, y: 590, width: 390, height: 254))
        attachment.layoutIfNeeded()

        XCTAssertTrue(window.subviews.contains(attachment.indicator))
        XCTAssertEqual(attachment.indicator.frame, window.bounds)
        XCTAssertFalse(attachment.indicator.guide.isUserInteractionEnabled)
        attachment.detach()
        XCTAssertNil(attachment.indicator.superview)
    }

    func testRenderedDashSitsOnTargetYAndNowhereElse() throws {
        let view = KeyboardTargetHeightGuideView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        view.previewHeight = 300
        let image = try render(view)
        XCTAssertTrue(hasOpaquePixel(in: image, y: 500), "目标线应画在 800-300=500")
        XCTAssertFalse(hasOpaquePixel(in: image, y: 400))
        XCTAssertFalse(hasOpaquePixel(in: image, y: 600))
        // 虚线：同一条线上应有间隙，不能是实线。
        XCTAssertFalse(isFullyOpaqueRow(in: image, y: 500))
    }

    func testDisplayLinkRunsAt120HzOnlyWhileActive() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }

        let indicator = KeyboardHeightDragIndicatorView(frame: window.bounds)
        window.addSubview(indicator)
        indicator.layoutIfNeeded()
        XCTAssertFalse(indicator.guide.isRunning, "键盘没出现时不该跑刷新")

        indicator.keyboardTop = 594
        indicator.isKeyboardVisible = true
        XCTAssertTrue(indicator.guide.isRunning)
        let range = try? XCTUnwrap(indicator.guide.displayLink?.preferredFrameRateRange)
        XCTAssertEqual(range?.preferred, 120)
        XCTAssertEqual(range?.maximum, 120)

        indicator.isKeyboardVisible = false
        XCTAssertFalse(indicator.guide.isRunning)
    }

    func testEachFrameTickRequestsRedraw() {
        let view = KeyboardTargetHeightGuideView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        view.previewHeight = 300
        let before = view.redrawRequests
        view.displayTick()
        view.displayTick()
        XCTAssertEqual(view.redrawRequests, before + 2)
        XCTAssertTrue(view.layer.needsDisplay())
    }

    // MARK: - human-verify #1 / #4 / #6

    /// 虚线与把手是同一个指示器：把手永远整体落在虚线上方固定的呼吸位上，两者不可能分开。
    func testHandleSitsAboveTheDashedLineInEveryState() {
        let indicator = KeyboardHeightDragIndicatorView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        indicator.isKeyboardVisible = true
        for (target, keyboardTop) in [(CGFloat(300), CGFloat(594)), (200, 594), (254, 2540), (386, 458)] {
            indicator.keyboardTop = keyboardTop
            indicator.targetHeight = target
            XCTAssertEqual(
                indicator.handle.center.y,
                KeyboardHeightGuideGeometry.handleCenterY(lineY: indicator.lastIndicatorY),
                accuracy: 0.001)
            // 把手底边整体在虚线之上：拖动时不会被手指或键盘窗口压住。
            XCTAssertLessThanOrEqual(
                indicator.handle.frame.maxY, indicator.lastIndicatorY + 0.001, "把手不能压在虚线上")
            XCTAssertEqual(indicator.handle.center.x, 195, accuracy: 0.001)
            XCTAssertEqual(indicator.guide.previewHeight, 844 - indicator.lastIndicatorY, accuracy: 0.001)
        }
    }

    /// 键盘隐藏时虚线和把手一起消失；键盘出现时一起回来。
    func testGuideAndHandleHideTogetherWithTheKeyboard() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        let attachment = KeyboardHeightDragIndicatorAttachmentView()
        window.rootViewController?.view.addSubview(attachment)
        let indicator = attachment.indicator

        attachment.apply(targetHeight: 254, keyboardFrame: nil)
        XCTAssertTrue(indicator.isHidden, "键盘不可见时两者都必须隐藏")
        XCTAssertFalse(indicator.isAccessibilityElement)

        attachment.apply(targetHeight: 254, keyboardFrame: CGRect(x: 0, y: 590, width: 390, height: 254))
        XCTAssertFalse(indicator.isHidden)
        XCTAssertTrue(indicator.isAccessibilityElement)
        XCTAssertTrue(indicator.guide.isRunning)

        // 收起键盘（frame 落到屏幕外）与键盘消失走同一条判据。
        attachment.apply(targetHeight: 254, keyboardFrame: CGRect(x: 0, y: 844, width: 390, height: 254))
        XCTAssertTrue(indicator.isHidden)
        XCTAssertFalse(indicator.guide.isRunning)
    }

    /// 键盘在窗口里换了位置（含切到系统键盘后同样报 frame）时，指示器只跟着重算，不会拆成两条。
    func testIndicatorKeepsOneYWhenTheKeyboardFrameChanges() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        let attachment = KeyboardHeightDragIndicatorAttachmentView()
        window.rootViewController?.view.addSubview(attachment)

        // 目标高度正好等于键盘高度时整条指示器停在键盘顶边之上（差半个把手）。
        let expected = 844 - 386 - KeyboardHeightGuideGeometry.parkedInset
        attachment.apply(targetHeight: 386, keyboardFrame: CGRect(x: 0, y: 458, width: 390, height: 386))
        XCTAssertFalse(attachment.indicator.isHidden)
        XCTAssertEqual(attachment.indicator.lastIndicatorY, expected, accuracy: 0.5)

        // 换成系统键盘（同高度、不同来源）后仍然只有一条指示器、同一个 Y。
        attachment.apply(targetHeight: 386, keyboardFrame: CGRect(x: 0, y: 458, width: 390, height: 386))
        XCTAssertEqual(attachment.indicator.lastIndicatorY, expected, accuracy: 0.5)
        XCTAssertEqual(
            attachment.indicator.handle.center.y,
            KeyboardHeightGuideGeometry.handleCenterY(lineY: attachment.indicator.lastIndicatorY),
            accuracy: 0.001)
    }

    // MARK: - human-verify #3

    /// 拖动中一次都不提交；只有抬手那一次才写 App Group 并发通知。
    func testDragOnlyCommitsOnRelease() {
        let indicator = KeyboardHeightDragIndicatorView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        indicator.keyboardTop = 590
        indicator.isKeyboardVisible = true
        var translations: [CGFloat] = []
        var commits = 0
        indicator.onDragChanged = { translations.append($0) }
        indicator.onDragEnded = { commits += 1 }

        for step in stride(from: CGFloat(0), through: -60, by: -10) {
            indicator.dragChanged(translationY: step)
            XCTAssertEqual(commits, 0, "拖动过程中不得提交")
        }
        XCTAssertEqual(translations.count, 7)
        indicator.dragEnded()
        XCTAssertEqual(commits, 1)
    }

    /// 键盘不可见时既不拖动也不提交，避免在收起状态下写共享存储。
    func testHiddenKeyboardIgnoredDragAndAccessibility() {
        let indicator = KeyboardHeightDragIndicatorView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        var events = 0
        indicator.onDragChanged = { _ in events += 1 }
        indicator.onDragEnded = { events += 1 }
        indicator.onAccessibilityAdjust = { _ in events += 1 }
        indicator.isKeyboardVisible = false

        indicator.dragChanged(translationY: -20)
        indicator.dragEnded()
        indicator.accessibilityIncrement()
        indicator.accessibilityDecrement()
        XCTAssertEqual(events, 0)
    }

    // MARK: - r11：首次松手 / 重置后虚线与把手必须留在真实键盘顶之上

    /// 报告比最新系统 frame 新（首次松手后）时，不得把指示器推到真实键盘顶下方。
    @MainActor
    func testLiveReportAfterReleaseKeepsIndicatorAboveRealKeyboardTop() {
        let (window, attachment) = makeAttachmentWindow()
        defer { window.isHidden = true }
        let realTop: CGFloat = 545
        // 系统 frame 停在真实键盘顶 545；自报 raw 上沿 620（= 874-254）比它新。
        attachment.apply(
            targetHeight: 254,
            keyboardFrame: CGRect(x: 0, y: realTop, width: 402, height: 329),
            keyboardFrameTime: 10,
            reportedKeyboardTop: 620,
            reportedKeyboardTopTime: 20)

        XCTAssertLessThanOrEqual(
            attachment.indicator.lastIndicatorY, realTop - KeyboardHeightGuideGeometry.parkedInset + 0.001,
            "自报总高不能把虚线推到真实键盘顶下方")
        assertBandStaysAbove(attachment.indicator, realTop: realTop)
    }

    /// 任意次数松手之后，虚线与把手命中带始终在真实键盘顶之上。
    @MainActor
    func testRepeatedReleaseCyclesKeepHitBandAboveKeyboardTop() {
        let (window, attachment) = makeAttachmentWindow()
        defer { window.isHidden = true }
        // 每一代 raw 上沿都比真实顶高 75（实测底部带），自报时间与 frame 时间交错。
        let steps: [(top: CGFloat, raw: CGFloat, frameTime: CFTimeInterval, reportTime: CFTimeInterval)] = [
            (545, 620, 10, 5),
            (525, 600, 20, 15),
            (525, 600, 20, 25),
            (505, 580, 30, 25),
            (505, 580, 30, 35),
            (545, 620, 40, 45),
        ]
        for step in steps {
            attachment.apply(
                targetHeight: 254,
                keyboardFrame: CGRect(x: 0, y: step.top, width: 402, height: 874 - step.top),
                keyboardFrameTime: step.frameTime,
                reportedKeyboardTop: step.raw,
                reportedKeyboardTopTime: step.reportTime)
            assertBandStaysAbove(attachment.indicator, realTop: step.top)
        }
    }

    /// 键盘里的重置（无 frame 通知）到更矮键盘：虚线与把手跟着下移到新的真实键盘顶。
    @MainActor
    func testResetToShorterKeyboardWithoutFrameMovesGuideToNewRealTop() {
        let (window, attachment) = makeAttachmentWindow()
        defer { window.isHidden = true }
        // 稳态：真实键盘顶 545，自报 raw 620（26 键 total 254，底部带 75）。
        attachment.apply(
            targetHeight: 254,
            keyboardFrame: CGRect(x: 0, y: 545, width: 402, height: 329),
            keyboardFrameTime: 10,
            reportedKeyboardTop: 620,
            reportedKeyboardTopTime: 5)
        let before = attachment.indicator.lastIndicatorY

        // 重置到更矮键盘（total 200 → raw 674），系统 frame 不更新，只有更新的自报到达。
        let newRealTop: CGFloat = 674 - 75  // 实测底部带 75：raw − band
        attachment.apply(
            targetHeight: 200,
            keyboardFrame: CGRect(x: 0, y: 545, width: 402, height: 329),
            keyboardFrameTime: 10,
            reportedKeyboardTop: 674,
            reportedKeyboardTopTime: 20)

        XCTAssertGreaterThan(attachment.indicator.lastIndicatorY, before, "重置到更矮键盘后虚线必须下移")
        XCTAssertEqual(
            attachment.indicator.lastIndicatorY, newRealTop - KeyboardHeightGuideGeometry.parkedInset,
            accuracy: 0.5, "必须落在新的真实键盘顶，而不是 raw sceneHeight - totalHeight")
        assertBandStaysAbove(attachment.indicator, realTop: newRealTop)
    }

    @MainActor
    private func makeAttachmentWindow() -> (UIWindow, KeyboardHeightDragIndicatorAttachmentView) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UIViewController()
        window.isHidden = false
        let attachment = KeyboardHeightDragIndicatorAttachmentView()
        window.rootViewController?.view.addSubview(attachment)
        attachment.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        return (window, attachment)
    }

    /// 整个命中带（含把手和 `+6` 余量）都必须留在真实键盘顶之上：键盘顶以下的点不得命中。
    @MainActor
    private func assertBandStaysAbove(_ indicator: KeyboardHeightDragIndicatorView, realTop: CGFloat) {
        let midX = indicator.bounds.midX
        XCTAssertTrue(indicator.point(inside: indicator.handle.center, with: nil))
        XCTAssertTrue(indicator.point(inside: CGPoint(x: midX, y: realTop - 1), with: nil))
        XCTAssertTrue(indicator.point(inside: CGPoint(x: midX, y: realTop - 45), with: nil))
        XCTAssertFalse(indicator.point(inside: CGPoint(x: midX, y: realTop - 46), with: nil))
        XCTAssertFalse(indicator.point(inside: CGPoint(x: midX, y: realTop), with: nil))
    }

    func testInputModeOnlySwitchesWhenCurrentIsNotAlreadyChinese() {
        let zh = KeyboardInputModePreference.preferredLanguage
        XCTAssertNil(KeyboardInputModePreference.indexToSelect(currentLanguage: zh, activeLanguages: [zh]))
        XCTAssertNil(KeyboardInputModePreference.indexToSelect(currentLanguage: nil, activeLanguages: ["en-US"]))
        XCTAssertEqual(
            KeyboardInputModePreference.indexToSelect(currentLanguage: nil, activeLanguages: ["en-US", zh]), 1)
        XCTAssertEqual(
            KeyboardInputModePreference.indexToSelect(currentLanguage: "en-US", activeLanguages: ["en-US", zh]), 1)
        // 公开 API 只有语言：同语言的其他键盘（如系统拼音）无法区分，选择只能按语言进行。
        XCTAssertEqual(
            KeyboardInputModePreference.indexToSelect(currentLanguage: "en-US", activeLanguages: [zh, zh]), 0)
    }

    private func render(_ view: UIView) throws -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds, format: format)
        return renderer.image { context in view.layer.render(in: context.cgContext) }
    }

    /// 取一行像素的 alpha。CGImage 的行原点在图片顶部，用 cropping 取整行再画进
    /// 已知格式的 4 字节 RGBA 缓冲，避免位图上下文纵轴翻转带来的行错位。
    private func alphaRow(in image: UIImage, y: Int) -> [UInt8] {
        guard let cgImage = image.cgImage, y >= 0, y < cgImage.height else { return [] }
        let width = cgImage.width
        guard
            let rowImage = cgImage.cropping(
                to: CGRect(x: 0, y: y, width: width, height: 1))
        else { return [] }
        var buffer = [UInt8](repeating: 0, count: width * 4)
        guard
            let context = CGContext(
                data: &buffer, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return [] }
        context.draw(rowImage, in: CGRect(x: 0, y: 0, width: width, height: 1))
        return stride(from: 3, to: buffer.count, by: 4).map { buffer[$0] }
    }

    private func hasOpaquePixel(in image: UIImage, y: Int) -> Bool {
        alphaRow(in: image, y: y).contains { $0 > 0 }
    }

    /// 虚线应有透明间隙：不是每个像素都不透明。
    private func isFullyOpaqueRow(in image: UIImage, y: Int) -> Bool {
        let row = alphaRow(in: image, y: y)
        return !row.isEmpty && row.allSatisfy { $0 > 0 }
    }
}
