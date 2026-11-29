import SwiftUI
import UIKit
import XCTest

@testable import Universe_Keyboard

/// PB-019-FEEDBACK-SLIDER-FIX-001：AppSliderHost 挂载与宿主高度契约。
///
/// 三个根因各对应一条红测：
/// 1. `outlineLayer` 默认填充黑色实心条 → 契约要求 fillColor 必须清空为透明。
/// 2. `gradientLayer` 从未挂进 layer 树（渐变银轨是死代码）→ 契约要求
///    `layoutIfNeeded()` 后 gradient 已挂载、且位于 trackLayer 之上。
/// 3. 宿主无 `intrinsicContentSize`，在 SwiftUI Form 行内塌缩为 0 高 →
///    契约要求高度恒为 `rowHeight`（28pt）。
final class AppSliderHostChromeTests: XCTestCase {
    @MainActor
    func testOutlineFillClearedAfterLayout() {
        let host = AppSliderHost(
            frame: CGRect(x: 0, y: 0, width: 200, height: AppSliderHost.rowHeight))
        host.layoutIfNeeded()
        XCTAssertEqual(host.chromeOutlineLayer.fillColor, UIColor.clear.cgColor)
    }

    @MainActor
    func testGradientMountedAboveTrackLayerAfterLayout() {
        let host = AppSliderHost(
            frame: CGRect(x: 0, y: 0, width: 200, height: AppSliderHost.rowHeight))
        // 挂载契约在 init 期即成立：gradient 已挂进 layer 树、位于 track 之上。
        // 注意不能在 layoutIfNeeded 之后校验「track 是直接子层」：refreshChrome
        // 会把 trackLayer 设为 gradientLayer.mask，而 CALayer 赋 mask 时会先
        // 把 mask 层从原 superlayer 摘除——这是 UIKit 预期语义，不是回归。
        let mounted = host.layer.sublayers ?? []
        guard
            let trackIndex = mounted.firstIndex(where: { $0 === host.chromeTrackLayer }),
            let gradientIndex = mounted.firstIndex(where: { $0 === host.chromeGradientLayer })
        else {
            return XCTFail("gradient/track 必须在 init 时挂进 host.layer")
        }
        XCTAssertLessThan(trackIndex, gradientIndex, "gradient 必须位于 track 之上")
        host.layoutIfNeeded()
        XCTAssertEqual(host.chromeGradientLayer.superlayer, host.layer)
    }

    @MainActor
    func testHostIntrinsicContentSizeIsRowHeight() {
        let host = AppSliderHost()
        XCTAssertEqual(host.intrinsicContentSize.height, AppSliderHost.rowHeight)
        XCTAssertEqual(host.intrinsicContentSize.height, 28)
        XCTAssertEqual(host.intrinsicContentSize.width, UIView.noIntrinsicMetric)
    }
}
