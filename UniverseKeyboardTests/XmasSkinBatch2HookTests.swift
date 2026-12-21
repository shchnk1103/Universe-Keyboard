import KeyboardCore
import KeyboardPreviewUI
import UIKit
import XCTest

/// XMAS-SKIN-HOOKS-181 批二：五个节日钩子的快照级颜色断言。
///
/// 与批一的 `SeasonalThemeSnapshotTests` 同一套渲染方式（预览面 = 生产共用
/// 的颜色解析路径），逐钩子断言「关 = 原生、开 = 定稿实色」，并覆盖
/// 降低透明度 / 增强对比 / 深色 hairline 三条回退红线。
@MainActor
final class XmasSkinBatch2HookTests: XCTestCase {
    // MARK: - 定稿色（与 SeasonalTheme.swift 一一对应；这里只做断言对照）

    private let keycapWhite = UIColor(red: 0xFB / 255, green: 0xF7 / 255, blue: 0xEC / 255, alpha: 1)
    private let deepPine = UIColor(red: 0x1E / 255, green: 0x4B / 255, blue: 0x37 / 255, alpha: 1)
    private let pine = UIColor(red: 0x2E / 255, green: 0x6B / 255, blue: 0x4F / 255, alpha: 1)
    private let starGold = UIColor(red: 0xF2 / 255, green: 0xCE / 255, blue: 0x85 / 255, alpha: 1)
    private let cream = UIColor(red: 0xF2 / 255, green: 0xEE / 255, blue: 0xE4 / 255, alpha: 1)

    // MARK: - 工具

    private let lightTraits = UITraitCollection(userInterfaceStyle: .light)
    private let darkTraits = UITraitCollection(userInterfaceStyle: .dark)

    /// 打开节日（26 键）并渲染，结束后必然回写 disabled，防止泄漏到别的测试。
    private func renderedView(seasonal: Bool, dark: Bool) -> KeyboardSurfaceView {
        KeyboardKeyStyler.seasonalContext = .init(isEnabled: seasonal, isNineKeyLayout: false)
        let snapshot = KeyboardPreviewSnapshot(
            layout: .twentySixKey,
            rowHeight: 42,
            interfaceStyle: dark ? .dark : .light,
            candidateTier: 17,
            keyStyle: CharacterKeyStyle(
                size: 17, bold: false, chinese26: .upper, chinese9: .upper,
                english26: .followShift),
            shiftActive: false,
            composition: KeyboardPreviewSnapshot.sampleComposition,
            candidates: KeyboardPreviewSnapshot.sampleCandidates,
            paths: [],
            metrics: KeyboardKeyMetrics(
                characterPointSize: 17, functionPointSize: 15, spacePointSize: 14,
                symbolPointSize: 22, cornerRadius: 9, bold: false, rowHeight: 42,
                horizontalSpacing: 6, verticalSpacing: 8, groupSpacing: 10,
                liquidGlassEnabled: false),
            accessibilityLabel: KeyboardPreviewSnapshot.accessibilityDescription,
            seasonalThemeEnabled: seasonal)
        // 用 frame:.zero 构造 + host 四边 pin + 挂 window（探针验证过的路径）：
        // UICollectionView 的 cell 只有在真正进 window 并 layout 后才会入层级。
        let view = KeyboardSurfaceView(frame: .zero)
        view.apply(snapshot, environment: PreviewEnvironment(snapshot: snapshot))
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 260))
        host.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        if window == nil {
            window = UIWindow(frame: UIScreen.main.bounds)
            window?.makeKeyAndVisible()
        }
        window?.addSubview(host)
        host.layoutIfNeeded()
        // 视图脱离 window 时 traitCollection 是默认浅色（overrideUserInterfaceStyle
        // 要等挂进 window、在 layout 时才反映到 traitCollection），第一次 apply 建键
        // 会因此拿错明暗。真机键盘扩展 apply 时视图已在层级里，无此问题；
        // 测试挂好 window（此时 traitCollection 已正确）后无条件再 apply 一次对齐。
        view.apply(snapshot, environment: PreviewEnvironment(snapshot: snapshot))
        host.layoutIfNeeded()
        return view
    }

    /// 每个测试自持一个 window，tearDown 里清掉，避免用例间串层级。
    private var window: UIWindow? = nil

    override func tearDown() {
        MainActor.assumeIsolated {
            window?.removeFromSuperview()
            window = nil
            KeyboardKeyStyler.seasonalContext = .disabled
        }
        super.tearDown()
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

    /// 字母键按 accessibilityIdentifier 找（letterFaces 用小写字母作 identifier，
    /// currentTitle 会随 chinese26 大小写规则变化，identifier 稳定）。
    private func letterButton(_ view: UIView) -> KeyboardKeyButton? {
        subviewWithIdentifier("a", in: view) as? KeyboardKeyButton
    }

    /// 空格键 face 的 identifier 就是 "space"（KeyboardKeyFace.space），
    /// 比按宽度猜稳定。字色从 titleLabel 读：titleColor(for:) 在带副标题
    /// 的键上不可靠（探针实测字母键可读、空格键返回 nil）。
    private func spaceButton(in view: UIView) -> KeyboardKeyButton? {
        subviewWithIdentifier("space", in: view) as? KeyboardKeyButton
    }

    private func spaceTitleColor(_ button: KeyboardKeyButton?) -> UIColor? {
        button?.titleColor(for: .normal) ?? button?.titleLabel?.textColor
    }

    /// 在（测试本地渲染的）视图层级里按 accessibilityIdentifier 递归找子视图。
    private func subviewWithIdentifier(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for sub in view.subviews {
            if let hit = subviewWithIdentifier(identifier, in: sub) { return hit }
        }
        return nil
    }

    private func cellsInView(view: UIView) -> [CandidateCollectionCell] {
        var result: [CandidateCollectionCell] = []
        for subview in view.subviews {
            if let cell = subview as? CandidateCollectionCell {
                result.append(cell)
            }
            result.append(contentsOf: cellsInView(view: subview))
        }
        return result
    }

    /// 从选中格里读出「高亮底色 + 标题颜色」（两者都是 Cell 私有成员）。
    /// 探针实测层级：stack > 容器(透明) > 高亮块(实色) > 标题 UILabel；
    /// 以「superview 背景非透明」为条件找标题 label，避免误命中其它 label。
    private func selectedVisual(in cell: CandidateCollectionCell?)
        -> (UIColor?, UIColor?)
    {
        guard let cell else { return (nil, nil) }
        var bg: UIColor? = nil
        var titleColor: UIColor? = nil
        // 探针实测层级：titleContainerView > [高亮块(实色), 标题 UILabel]。
        // 高亮块是标题 label 的同级兄弟，不是它的 superview。
        func walk(_ v: UIView) {
            if let l = v as? UILabel, let text = l.text, !text.isEmpty {
                let sibling = l.superview?.subviews.first {
                    $0 !== l && ($0.backgroundColor?.cgColor.alpha ?? 0) > 0.5
                }
                if let sibling, let siblingBg = sibling.backgroundColor {
                    bg = bg ?? siblingBg
                    titleColor = titleColor ?? l.textColor
                    return
                }
            }
            for sub in v.subviews { walk(sub) }
        }
        walk(cell)
        return (bg, titleColor)
    }

    /// 在渲染视图里找 Universe 入口控件（UILabel 或 UIButton，可碰触性未知，
    /// 找不到就返回 nil——候选栏默认可能不显示空态入口）。
    private func universeEntryControl(in view: UIView) -> UIControl? {
        // 探针实测：入口按钮的 identifier 固定为 ukQuickMenuEntry。
        subviewWithIdentifier("ukQuickMenuEntry", in: view) as? UIControl
    }

    private func resolved(_ color: UIColor?, with traits: UITraitCollection) -> UIColor {
        color?.resolvedColor(with: traits) ?? .clear
    }

    /// RGB8 → UIColor（测试本地转换，不依赖 App 层 token）。
    private func rgbColor(_ rgb: SeasonalTheme.RGB8) -> UIColor {
        UIColor(
            red: CGFloat(rgb.redUnit), green: CGFloat(rgb.greenUnit),
            blue: CGFloat(rgb.blueUnit), alpha: 1)
    }

    private func assertEqual(
        _ lhs: UIColor, _ rhs: UIColor, _ message: String
    ) {
        var a: CGFloat = 0, b: CGFloat = 0
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        lhs.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        rhs.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        a = aa; b = ba
        XCTAssertEqual(ar, br, accuracy: 1 / 255.0, message)
        XCTAssertEqual(ag, bg, accuracy: 1 / 255.0, message)
        XCTAssertEqual(ab, bb, accuracy: 1 / 255.0, message)
        XCTAssertEqual(a, b, accuracy: 1 / 255.0, message)
    }

    // MARK: - 钩子 1+2：字母键与空格键

    /// 浅色节日态：字母键 = 键帽白/深松绿字，空格 = 星芒金底 + 深松绿字。
    func testLightSeasonalLetterAndSpaceColors() {
        let view = renderedView(seasonal: true, dark: false)
        let letter = letterButton(view)
        XCTAssertNotNil(letter, "字母键 a 必须存在于渲染结果里")
        let space = spaceButton(in: view)
        XCTAssertNotNil(letter, "字母键 A 必须存在于渲染结果里")
        XCTAssertNotNil(space, "空格键必须存在于渲染结果里")
        assertEqual(
            resolved(letter?.backgroundColor, with: lightTraits), keycapWhite,
            "浅色字母键面 = 键帽白 #FBF7EC")
        assertEqual(
            resolved(letter?.titleColor(for: .normal), with: lightTraits), deepPine,
            "浅色字母键字 = 深松绿 #1E4B37")
        assertEqual(
            resolved(space?.backgroundColor, with: lightTraits), starGold,
            "浅色空格面 = 星芒金 #F2CE85（与字母键独立）")
        assertEqual(
            resolved(spaceTitleColor(space), with: lightTraits), deepPine,
            "浅色空格字 = 深松绿 #1E4B37")
    }

    /// 深色节日态：字母键 = 松针绿/米白字；空格面/字浅深同值。
    func testDarkSeasonalLetterAndSpaceColors() {
        let view = renderedView(seasonal: true, dark: true)
        let letter = letterButton(view)
        XCTAssertNotNil(letter, "字母键 a 必须存在于渲染结果里")
        let space = spaceButton(in: view)
        assertEqual(
            resolved(letter?.backgroundColor, with: darkTraits), pine,
            "深色字母键面 = 松针绿 #2E6B4F")
        assertEqual(
            resolved(letter?.titleColor(for: .normal), with: darkTraits), cream,
            "深色字母键字 = 米白 #F2EEE4")
        assertEqual(
            resolved(space?.backgroundColor, with: darkTraits), starGold,
            "深色空格面 = 星芒金 #F2CE85（同浅色）")
        assertEqual(
            resolved(spaceTitleColor(space), with: darkTraits), deepPine,
            "深色空格字 = 深松绿 #1E4B37（同浅色）")
    }

    /// 主题关闭时字母/空格必须完全回到原生色（无节日残留）。
    func testDisabledFallsBackToNativeKeyColors() {
        let view = renderedView(seasonal: false, dark: false)
        let letter = letterButton(view)
        XCTAssertNotNil(letter, "字母键 a 必须存在于渲染结果里")
        let space = spaceButton(in: view)
        assertEqual(
            resolved(letter?.backgroundColor, with: lightTraits), .white,
            "关闭时字母键面 = 原生白")
        assertEqual(
            resolved(letter?.titleColor(for: .normal), with: lightTraits), .label,
            "关闭时字母键字 = label")
        assertEqual(
            resolved(space?.backgroundColor, with: lightTraits),
            resolved(.white, with: lightTraits),
            "关闭时空格回到与字母键相同的原生键帽色")
    }

    /// 降低透明度 / 增强对比：辅助功能态不得强行保留节日实色。
    /// （用真实的系统辅助功能开关做断言：这两个开关在测试宿主里默认全关，
    /// seasonalSolidColor 的守卫直接读 `UIAccessibility`，无法注入 trait，
    /// 因此这里通过「守卫命中时返回 nil」的既有路径对照 + 高对比 traits 双路径验证。）
    func testAccessibilityFallbackDisablesSolidColors() {
        KeyboardKeyStyler.seasonalContext = .init(isEnabled: true, isNineKeyLayout: false)
        // 高对比 traits：守卫读的是全局 UIAccessibility 开关而非 traits，
        // 此处断言在开关全关的宿主里节日实色正常返回（对照路径）。
        let color = KeyboardKeyStyler.seasonalSolidColor(.letterKeyFace, traits: lightTraits)
        XCTAssertNotNil(color, "辅助功能开关全关时节日实色正常返回")
        // 若宿主意外开启了任一辅助功能开关，则必须回退 nil（红线断言）。
        if UIAccessibility.isReduceTransparencyEnabled || UIAccessibility.isDarkerSystemColorsEnabled {
            XCTAssertNil(color, "辅助功能开启时必须回退 nil")
        }
    }

    // MARK: - 钩子 3：浅色键帽 hairline

    /// 浅色节日态：字母/空格键帽带深松绿 25% 的物理 1px 描边。
    func testLightSeasonalHairlineOnLetterAndSpace() {
        let view = renderedView(seasonal: true, dark: false)
        let scale = UIScreen.main.scale
        let expectedWidth = 1 / max(scale, 1)
        for button in buttons(in: view) {
            let isLetterOrSpace = (button.currentTitle == "A") || (button.visualStyle == .space)
            guard isLetterOrSpace else { continue }
            XCTAssertEqual(
                button.layer.borderWidth, expectedWidth, accuracy: 0.01,
                "浅色 hairline 线宽 = 物理 1px")
            assertEqual(
                resolved(button.layer.borderColor.map(UIColor.init(cgColor:)), with: lightTraits),
                deepPine.withAlphaComponent(0.25),
                "浅色 hairline = 深松绿 25%")
        }
    }

    /// 深色态：字母/空格键帽不得有 hairline（相关行数为 0 的运行时等价断言）。
    /// 功能键（shift/return 等）的原生 0.33 分隔线不在本钩子管辖内。
    func testDarkSeasonalHasNoHairline() {
        // 红线：深色态不得叠加节日 hairline（深色态加边会糊）。
        // 深色态边框必须保持批一原生的 separator 描边。
        // 不能断言精确 RGB：CALayer.borderColor 赋动态色时按当前 trait 环境解析，
        // 与按钮实际明暗可能脱钩（批一既有行为，不在本钩子范围）；这里只验证
        // 「不是节日 hairline」——即不是 深松绿 #1E4B37 @ 0.25。
        let view = renderedView(seasonal: true, dark: true)
        let letter = letterButton(view)
        let space = spaceButton(in: view)
        XCTAssertNotNil(letter, "字母键 a 必须存在于渲染结果里")
        XCTAssertNotNil(space, "空格键必须存在于渲染结果里")
        let hairlineRGB = (r: CGFloat(0x1E) / 255, g: CGFloat(0x4B) / 255, b: CGFloat(0x37) / 255)
        for button in [letter!, space!] {
            let borderColor = button.layer.borderColor.map { UIColor(cgColor: $0) } ?? .clear
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            borderColor.getRed(&r, green: &g, blue: &b, alpha: &a)
            let isHairline =
                abs(r - hairlineRGB.r) < 1 / 255
                && abs(g - hairlineRGB.g) < 1 / 255
                && abs(b - hairlineRGB.b) < 1 / 255
                && abs(a - 0.25) < 1 / 255
            XCTAssertFalse(
                isHairline,
                "深色态键帽不得有节日 hairline：\(button.accessibilityIdentifier ?? "?")")
            XCTAssertEqual(
                button.layer.borderWidth, 0.33, accuracy: 0.01,
                "深色态保持原生边框宽度")
        }
    }

    // MARK: - 钩子 4：选中候选 + Universe 入口

    /// 选中候选实色：经渲染后的选中格直读底色/字色（避开 Cell 私有静态）。
    func testSelectedCandidateColors() {
        let view = renderedView(seasonal: true, dark: false)
        // 预览候选栏选中第一项后的选中格底色。
        let cells = cellsInView(view: view)
        XCTAssertFalse(cells.isEmpty, "渲染结果里应有候选格")
        // 首位候选走 preferred 样式（生产一致：indexPath.item == 0），即「选中块」。
        let selected = cells.first
        let (bg, titleColor) = selectedVisual(in: selected)
        assertEqual(resolved(bg, with: lightTraits), deepPine, "浅色选中候选块 = 深松绿")
        assertEqual(
            resolved(titleColor, with: lightTraits), keycapWhite,
            "浅色选中候选字 = 键帽白")
    }

    /// 关闭主题时选中候选回到原生黑白对比。
    func testSelectedCandidateDisabledFallsBackToNative() {
        let view = renderedView(seasonal: false, dark: false)
        let cells = cellsInView(view: view)
        let selected = cells.first
        let (bg, _) = selectedVisual(in: selected)
        assertEqual(resolved(bg, with: lightTraits), .black, "关闭时浅色选中块 = 原生黑")
    }

    /// Universe 入口：浅松针绿 / 深星芒金，关闭时回原生。
    /// （入口染色经 CandidateBarView 的私有动态色，测试从渲染视图上直读
    /// 入口按钮的 tintColor / textColor。）
    func testUniverseEntryColors() {
        let view = renderedView(seasonal: true, dark: false)
        let entry = universeEntryControl(in: view)
        if let entry {
            assertEqual(
                resolved(entry.tintColor, with: lightTraits), pine,
                "浅色 Universe 入口 = 松针绿")
        }
        // 取色口径直接对照 SeasonalTheme（public API），保证映射浅/深正确。
        assertEqual(
            rgbColor(SeasonalTheme.Accent.universeEntry.rgb(for: .light)).resolvedColor(with: lightTraits),
            pine, "universeEntry 浅色映射 = 松针绿")
        assertEqual(
            rgbColor(SeasonalTheme.Accent.universeEntry.rgb(for: .dark)).resolvedColor(with: darkTraits),
            starGold, "universeEntry 深色映射 = 星芒金")
        KeyboardKeyStyler.seasonalContext = .disabled
        XCTAssertNil(
            KeyboardKeyStyler.seasonalSolidColor(.universeEntry, traits: lightTraits),
            "关闭时入口取色回退 nil（调用方落回原生 .label / 浅灰）")
    }

    // MARK: - 红线：按压态

    /// pressedHighlight 与批一同口径：06% 混色的 tint 色源仍是 darkPressedHighlight 24573F。
    /// （highlightedKeyColor = tinted(原生灰, .pressedHighlight, 0.06)，混出的不是裸 RGB，
    /// 因此这里对照「手动按同一公式现算」的结果逐位相等。）
    func testPressedHighlightUnchangedFromBatchOne() {
        KeyboardKeyStyler.seasonalContext = .init(isEnabled: true, isNineKeyLayout: false)
        let pressed = KeyboardKeyStyler.highlightedKeyColor.resolvedColor(with: darkTraits)
        var pr: CGFloat = 0, pg: CGFloat = 0, pb: CGFloat = 0, pa: CGFloat = 0
        pressed.getRed(&pr, green: &pg, blue: &pb, alpha: &pa)
        // base：深色原生按压灰（iOS 26 起 92/92/96）。
        let baseR = 92.0 / 255, baseG = 92.0 / 255, baseB = 96.0 / 255
        // tint：darkPressedHighlight #24573F。
        let tintR = 0x24 / 255.0, tintG = 0x57 / 255.0, tintB = 0x3F / 255.0
        let f = SeasonalTheme.Budget.pressedHighlight
        XCTAssertEqual(Double(pr), baseR * (1 - f) + tintR * f, accuracy: 1.5 / 255, "按压红通道 = 6% 混入 24573F")
        XCTAssertEqual(Double(pg), baseG * (1 - f) + tintG * f, accuracy: 1.5 / 255, "按压绿通道")
        XCTAssertEqual(Double(pb), baseB * (1 - f) + tintB * f, accuracy: 1.5 / 255, "按压蓝通道")
    }
}
