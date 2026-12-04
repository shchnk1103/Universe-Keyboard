import KeyboardCore
import KeyboardPreviewUI
import UIKit
import XCTest

@testable import Universe_Keyboard

/// 设置预览必须和扩展画同一面键盘：行高严格相等、九键底行与网格同宽、
/// 九键右列中间是 `^_^` 文本颜表情键。这里的数值都是真实 UIKit 布局后测出来的。
@MainActor
final class KeyboardPreviewLayoutParityTests: XCTestCase {
    private let width = KeyboardAppearanceHeightDraft.previewWidth(screenWidth: 402)

    // MARK: 26 键

    /// 四行严格等高：底行不得比上面三行高（或矮）。按设置页真正使用的三种帧高各测一次。
    func testTwentySixKeyFourRowsAreEqualHeightInEveryPreviewFrame() {
        let stylePageHeight = KeyboardSurfacePreviewHeight.stylePage(layout: .twentySixKey)
        let defaultHeight =
            4 * CGFloat(KeyboardHeightSettings.defaultRowHeight) + KeyboardAppearanceHeightDraft.chromeHeight
        let minimumHeight = KeyboardAppearanceHeightDraft.minimumPreviewHeight
        let frames: [(String, CGFloat)] = [
            ("字符键样式页 42pt 行高", stylePageHeight),
            ("键盘高度页默认 45pt 行高", defaultHeight),
            ("键盘高度页最小高度", minimumHeight),
        ]
        for (label, frameHeight) in frames {
            let surface = laidOut(layout: .twentySixKey, surfaceHeight: frameHeight)
            let rows = ["q", "a", "z"].compactMap { surface.button(identifier: $0)?.superview }
            guard let bottom = surface.button(identifier: "space")?.superview else {
                return XCTFail("26 键底行没有空格键")
            }
            let heights = (rows + [bottom]).map { $0.frame.height }
            XCTAssertEqual(heights.count, 4)
            let spread = heights.max()! - heights.min()!
            print(
                "MEASURED 26key \(label): frame=\(fmt(frameHeight)) rows(q,a,z,bottom)="
                    + heights.map(fmt).joined(separator: ", ") + " spread=\(fmt(spread))")
            XCTAssertLessThanOrEqual(spread, 0.5, "\(label) 四行高度差超过 0.5pt")
            XCTAssertEqual(heights.first!, heights.last!, accuracy: 0.5, "\(label) 底行与首行不等高")

            // 四行 + 固定 chrome（含行间距）必须正好等于帧高：没有余量漏到底行。
            let used =
                heights.reduce(0, +)
                + KeyboardSurfaceBudget.chromeHeight(includesPathBar: false)
            XCTAssertEqual(used, frameHeight, accuracy: 0.5, "\(label) 行高没有吃满帧高")
        }
    }

    // MARK: 九键

    /// 九键底行表情键与上方「中」键同宽，且左网格四行等高。
    func testNineKeyBottomRowMatchesGridColumnWidthAndRowHeight() {
        let stylePageHeight = KeyboardSurfacePreviewHeight.stylePage(layout: .nineKey)
        let surface = laidOut(layout: .nineKey, surfaceHeight: stylePageHeight)

        let emoji = try? XCTUnwrap(surface.button(identifier: "emoji"))
        let zhong = try? XCTUnwrap(surface.button(identifier: "mode"))
        guard let emoji, let zhong else { return XCTFail("九键底行缺少表情键或中键") }
        let widthDelta = abs(emoji.bounds.width - zhong.bounds.width)
        print(
            "MEASURED 9key 底行表情键宽=\(fmt(emoji.bounds.width)) 中键宽=\(fmt(zhong.bounds.width)) "
                + "差=\(fmt(widthDelta))")
        XCTAssertLessThanOrEqual(widthDelta, 0.5, "九键底行表情键与中键不同宽")

        // Column alignment, not just width: the emoji key must sit directly under
        // `中` in the surface's coordinate space.
        let emojiLeft = emoji.convert(emoji.bounds, to: surface).minX
        let zhongLeft = zhong.convert(zhong.bounds, to: surface).minX
        print(
            "MEASURED 9key 列对齐 表情=" + fmt(emojiLeft) + " 中=" + fmt(zhongLeft)
                + " 差=" + fmt(abs(emojiLeft - zhongLeft)))
        XCTAssertLessThanOrEqual(abs(emojiLeft - zhongLeft), 0.5, "九键底行表情键未与中键同列")

        let rows = ["2", "5", "mode"].compactMap { surface.button(identifier: $0)?.superview }
        guard let bottom = emoji.superview, rows.count == 3 else {
            return XCTFail("九键网格行数量不符")
        }
        let heights = (rows + [bottom]).map { $0.frame.height }
        let spread = heights.max()! - heights.min()!
        print(
            "MEASURED 9key 帧高=\(fmt(stylePageHeight)) 左网格四行="
                + heights.map(fmt).joined(separator: ", ") + " 差=\(fmt(spread))")
        XCTAssertLessThanOrEqual(spread, 0.5, "九键左网格四行不等高")

        // 右列：删除/颜表情与网格单元行等高，双高回车 = 2×单元 + 组间距。
        let unit = heights[0]
        for identifier in ["delete", "kaomoji"] {
            guard let key = surface.button(identifier: identifier) else {
                return XCTFail("九键右列缺少 \(identifier)")
            }
            XCTAssertEqual(key.bounds.height, unit, accuracy: 0.5, "九键右列 \(identifier) 与网格行不等高")
        }
        guard let returnKey = surface.button(identifier: "return") else { return XCTFail("九键缺少回车键") }
        print(
            "MEASURED 9key 右列 delete=\(fmt(surface.button(identifier: "delete")!.bounds.height)) "
                + "kaomoji=\(fmt(surface.button(identifier: "kaomoji")!.bounds.height)) "
                + "return=\(fmt(returnKey.bounds.height)) 期望return=\(fmt(unit * 2 + KeyboardSurfaceBudget.groupSpacing))"
        )
        XCTAssertEqual(
            returnKey.bounds.height,
            unit * 2 + KeyboardSurfaceBudget.groupSpacing,
            accuracy: 0.5,
            "九键双高回车与单元行高度不一致")
    }

    /// 九键右列中间是生产用的 `^_^` 文本键（KaomojiChrome），不是 emoji 笑脸符号。
    func testNineKeyRightColumnMiddleKeyIsKaomojiText() throws {
        let surface = laidOut(
            layout: .nineKey, surfaceHeight: KeyboardSurfacePreviewHeight.stylePage(layout: .nineKey))
        let key = try XCTUnwrap(surface.button(identifier: "kaomoji"))
        XCTAssertEqual(key.title(for: .normal), KaomojiChrome.keyTitle)
        XCTAssertEqual(key.title(for: .normal), "^_^")
        XCTAssertNil(key.image(for: .normal), "颜表情键画成了符号图")
        XCTAssertEqual(key.visualStyle, .function)
        XCTAssertEqual(key.titleLabel?.adjustsFontSizeToFitWidth, true)
        XCTAssertEqual(key.titleLabel?.minimumScaleFactor ?? 0, 0.55, accuracy: 0.001)
        XCTAssertEqual(key.accessibilityLabel, KaomojiChrome.accessibilityLabel)
        XCTAssertNil(surface.button(identifier: "emoji-side"), "旧的表情符号键还留在预览里")
        print("MEASURED 9key 右列中间键 title=\(key.title(for: .normal) ?? "nil") image=nil style=function")
    }

    // MARK: helpers

    private func laidOut(layout: KeyboardLayoutStyle, surfaceHeight: CGFloat) -> KeyboardSurfaceView {
        let includesPathBar = layout == .nineKey
        let rowHeight =
            KeyboardSurfaceBudget.rowHeight(
                surfaceHeight: surfaceHeight,
                verticalSpacing: KeyboardSurfaceBudget.verticalSpacing,
                groupSpacing: KeyboardSurfaceBudget.groupSpacing,
                includesPathBar: includesPathBar) ?? 45
        let snapshot = KeyboardPreviewSnapshot(
            layout: layout,
            rowHeight: rowHeight,
            interfaceStyle: .light,
            candidateTier: 17,
            keyStyle: CharacterKeyStyle(
                size: 17, bold: false, chinese26: .upper, chinese9: .upper, english26: .followShift),
            shiftActive: false,
            composition: KeyboardPreviewSnapshot.sampleComposition,
            candidates: KeyboardPreviewSnapshot.sampleCandidates,
            paths: includesPathBar ? KeyboardPreviewSnapshot.samplePaths : [],
            metrics: KeyboardKeyMetrics(
                characterPointSize: 17, functionPointSize: 15, spacePointSize: 14, symbolPointSize: 22,
                cornerRadius: 9, bold: false, rowHeight: rowHeight, horizontalSpacing: 6,
                verticalSpacing: KeyboardSurfaceBudget.verticalSpacing,
                groupSpacing: KeyboardSurfaceBudget.groupSpacing, liquidGlassEnabled: false),
            accessibilityLabel: KeyboardPreviewSnapshot.accessibilityDescription
        )
        let surface = KeyboardSurfaceView(frame: .zero)
        let host = UIView(frame: CGRect(x: 0, y: 0, width: width, height: surfaceHeight))
        host.addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            surface.topAnchor.constraint(equalTo: host.topAnchor),
            surface.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        surface.apply(snapshot, environment: PreviewEnvironment(snapshot: snapshot))
        host.layoutIfNeeded()
        return surface
    }

    private func fmt(_ value: CGFloat) -> String {
        String(format: "%.2f", value)
    }
}

/// 字符键样式页给预览的帧高。页面本身用 `KeyboardSurfaceBudget` 算，
/// 测试直接调同一函数，避免再抄一个常数。
enum KeyboardSurfacePreviewHeight {
    static let stylePageRowHeight: CGFloat = 42

    static func stylePage(layout: KeyboardLayoutStyle) -> CGFloat {
        KeyboardSurfaceBudget.surfaceHeight(
            rowHeight: stylePageRowHeight,
            verticalSpacing: KeyboardSurfaceBudget.verticalSpacing,
            groupSpacing: KeyboardSurfaceBudget.groupSpacing,
            includesPathBar: layout == .nineKey)
    }
}
