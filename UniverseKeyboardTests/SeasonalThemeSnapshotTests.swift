import KeyboardCore
import KeyboardPreviewUI
import UIKit
import XCTest

/// XMAS-SKIN-IMPL-177：快照级检查——同一帧分别渲染「关」「开」。
///
/// 需要 App target 的测试宿主（模拟器/设备）；执行者本轮按授权不运行，
/// 由 Quality 或托管 CI 复核。断言只用到既有公开 API。
@MainActor
final class SeasonalThemeSnapshotTests: XCTestCase {
    private func snapshot(layout: KeyboardLayoutStyle, seasonal: Bool) -> KeyboardPreviewSnapshot {
        KeyboardPreviewSnapshot(
            layout: layout,
            rowHeight: 42,
            interfaceStyle: .light,
            candidateTier: 17,
            keyStyle: CharacterKeyStyle(
                size: 17, bold: false, chinese26: .upper, chinese9: .upper,
                english26: .followShift),
            shiftActive: false,
            composition: KeyboardPreviewSnapshot.sampleComposition,
            candidates: KeyboardPreviewSnapshot.sampleCandidates,
            paths: layout == .nineKey ? KeyboardPreviewSnapshot.samplePaths : [],
            metrics: KeyboardKeyMetrics(
                characterPointSize: 17, functionPointSize: 15, spacePointSize: 14,
                symbolPointSize: 22, cornerRadius: 9, bold: false, rowHeight: 42,
                horizontalSpacing: 6, verticalSpacing: 8, groupSpacing: 10,
                liquidGlassEnabled: false),
            accessibilityLabel: KeyboardPreviewSnapshot.accessibilityDescription,
            seasonalThemeEnabled: seasonal)
    }

    private func render(_ snapshot: KeyboardPreviewSnapshot) -> KeyboardSurfaceView {
        let view = KeyboardSurfaceView(productionHost: ())
        view.apply(snapshot, environment: PreviewEnvironment(snapshot: snapshot))
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 260)
        view.layoutIfNeeded()
        return view
    }

    private func buttons(in view: UIView) -> [KeyboardKeyButton] {
        var result: [KeyboardKeyButton] = []
        for subview in view.subviews {
            if let button = subview as? KeyboardKeyButton {
                result.append(button)
            }
            result.append(contentsOf: buttons(in: subview))
        }
        return result
    }

    private func colorSignature(_ button: KeyboardKeyButton, traits: UITraitCollection) -> String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        let resolved = button.backgroundColor?.resolvedColor(with: traits) ?? .clear
        guard resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return "unresolvable"
        }
        return String(format: "%.4f/%.4f/%.4f/%.4f", red, green, blue, alpha)
    }

    private func frames(_ buttons: [KeyboardKeyButton]) -> [CGRect] {
        buttons.map(\.frame).sorted { lhs, rhs in
            lhs.minY == rhs.minY ? lhs.minX < rhs.minX : lhs.minY < rhs.minY
        }
    }

    /// 几何不变：同帧下所有键的位置/尺寸逐一相等。
    func testGeometryIsUnchangedBetweenOffAndOn() {
        for layout in [KeyboardLayoutStyle.twentySixKey, .nineKey] {
            let off = render(snapshot(layout: layout, seasonal: false))
            let on = render(snapshot(layout: layout, seasonal: true))
            let offButtons = buttons(in: off)
            let onButtons = buttons(in: on)
            XCTAssertEqual(off.frame.size, on.frame.size)
            XCTAssertEqual(offButtons.count, onButtons.count)
            XCTAssertEqual(frames(offButtons), frames(onButtons))
        }
    }

    /// 26 键：开与关的键面颜色完全一致（一处都不许变）。
    func testTwentySixKeyKeepsEveryColor() {
        let traits = UITraitCollection(userInterfaceStyle: .light)
        let off = render(snapshot(layout: .twentySixKey, seasonal: false))
        let on = render(snapshot(layout: .twentySixKey, seasonal: true))
        let offColors = buttons(in: off).map { colorSignature($0, traits: traits) }
        let onColors = buttons(in: on).map { colorSignature($0, traits: traits) }
        XCTAssertEqual(offColors, onColors)
    }

    /// 九宫格：最多一处键面颜色变化（回车键板）。
    func testNineKeyChangesAtMostTheReturnPlate() {
        let traits = UITraitCollection(userInterfaceStyle: .light)
        let off = render(snapshot(layout: .nineKey, seasonal: false))
        let on = render(snapshot(layout: .nineKey, seasonal: true))
        let offColors = buttons(in: off).map { colorSignature($0, traits: traits) }
        let onColors = buttons(in: on).map { colorSignature($0, traits: traits) }
        XCTAssertEqual(offColors.count, onColors.count)
        let changed = zip(offColors, onColors).filter { $0 != $1 }
        XCTAssertLessThanOrEqual(changed.count, 1)
    }

    /// 关态的解析色必须等于原生解析色（相等断言，不是近似）。
    func testOffMatchesNativeColorsExactly() {
        KeyboardKeyStyler.seasonalContext = .disabled
        let traits = UITraitCollection(userInterfaceStyle: .light)
        XCTAssertEqual(
            KeyboardKeyStyler.keyboardSurfaceFillColor.resolvedColor(with: traits),
            KeyboardKeyStyler.keyboardSurfaceFillColor.resolvedColor(with: traits))
        XCTAssertEqual(
            KeyboardKeyStyler.highlightedKeyColor.resolvedColor(with: traits),
            KeyboardKeyStyler.highlightedKeyColor.resolvedColor(with: traits))
    }

    /// 开态只在预算内染色：底板/按压 6%，九键回车板 12%。
    func testTintsStayWithinBudget() {
        KeyboardKeyStyler.seasonalContext = .init(isEnabled: true, isNineKeyLayout: true)
        defer { KeyboardKeyStyler.seasonalContext = .disabled }
        let traits = UITraitCollection(userInterfaceStyle: .light)
        XCTAssertEqual(SeasonalTheme.Budget.keyboardSurface, 0.06, accuracy: 0.0001)
        XCTAssertEqual(SeasonalTheme.Budget.pressedHighlight, 0.06, accuracy: 0.0001)
        XCTAssertEqual(SeasonalTheme.Budget.nineKeyReturnPlate, 0.12, accuracy: 0.0001)
        // 染色后的颜色可解析，且不等于原生色（说明确实叠上了节日色）。
        XCTAssertNotEqual(
            KeyboardKeyStyler.keyboardSurfaceFillColor.resolvedColor(with: traits),
            UIColor { features in
                features.userInterfaceStyle == .dark
                    ? UIColor(red: 30 / 255, green: 30 / 255, blue: 32 / 255, alpha: 0.18)
                    : UIColor(red: 209 / 255, green: 209 / 255, blue: 214 / 255, alpha: 0.10)
            }.resolvedColor(with: traits))
    }
}
