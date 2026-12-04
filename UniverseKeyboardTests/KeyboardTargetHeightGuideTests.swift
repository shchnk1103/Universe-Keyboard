import UIKit
import XCTest

@testable import Universe_Keyboard

/// 目标高度线的几何、渲染与刷新机制测试。全部观察真实视图行为，不读源码字符串。
@MainActor
final class KeyboardTargetHeightGuideTests: XCTestCase {
    func testLineIsMeasuredFromAbsoluteWindowBottom() {
        // 844 的屏幕、300 的目标高度 => 544，安全区不参与计算。
        XCTAssertEqual(KeyboardHeightGuideGeometry.lineY(viewHeight: 844, previewHeight: 300), 544)
        XCTAssertEqual(KeyboardHeightGuideGeometry.lineY(viewHeight: 844, previewHeight: 0), 844)
        XCTAssertEqual(KeyboardHeightGuideGeometry.lineY(viewHeight: 844, previewHeight: 900), 0)
        XCTAssertEqual(KeyboardHeightGuideGeometry.lineY(viewHeight: 844, previewHeight: .nan), 0)
    }

    func testGuideIsAttachedToWindowAtFullScreenCoordinatesAndNotInteractive() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }

        let attachment = KeyboardTargetHeightGuideAttachmentView()
        attachment.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
        window.rootViewController?.view.addSubview(attachment)
        attachment.layoutIfNeeded()

        XCTAssertTrue(window.subviews.contains(attachment.guide))
        XCTAssertEqual(attachment.guide.frame, window.bounds)
        XCTAssertFalse(attachment.guide.isUserInteractionEnabled)
        attachment.detach()
        XCTAssertNil(attachment.guide.superview)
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

        let attachment = KeyboardTargetHeightGuideAttachmentView()
        window.rootViewController?.view.addSubview(attachment)
        attachment.layoutIfNeeded()

        XCTAssertFalse(attachment.guide.isRunning)
        attachment.isActive = true
        XCTAssertTrue(attachment.guide.isRunning)
        let range = try? XCTUnwrap(attachment.guide.displayLink?.preferredFrameRateRange)
        XCTAssertEqual(range?.preferred, 120)
        XCTAssertEqual(range?.maximum, 120)

        attachment.isActive = false
        XCTAssertFalse(attachment.guide.isRunning)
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
