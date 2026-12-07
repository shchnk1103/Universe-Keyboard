import KeyboardCore
import KeyboardPreviewUI
import SwiftUI
import XCTest

@testable import Universe_Keyboard

/// doc-r3 subpage contracts that are not the r2 row-height numbers.
nonisolated final class KeyboardAppearanceSubpageTests: XCTestCase {
    @MainActor
    func testPreviewPickerDoesNotWriteLayoutStyleOrSchemeBindings() throws {
        let suite = "layout-preview-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("nine_key", forKey: KeyboardLayoutSettingsKey.layoutStyle)
        defaults.set("luna_pinyin", forKey: KeyboardLayoutSettingsKey.schemeBinding26)
        defaults.set("t9", forKey: KeyboardLayoutSettingsKey.schemeBinding9)

        var selection = KeyboardLayoutPreviewSelection(layout: KeyboardLayoutPreviewSelection.loaded(from: defaults))
        XCTAssertEqual(selection.layout, .nineKey)
        selection.selectPreview(.twentySixKey)
        XCTAssertEqual(selection.layout, .twentySixKey)
        XCTAssertEqual(defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle), "nine_key")
        XCTAssertEqual(defaults.string(forKey: KeyboardLayoutSettingsKey.schemeBinding26), "luna_pinyin")
        XCTAssertEqual(defaults.string(forKey: KeyboardLayoutSettingsKey.schemeBinding9), "t9")

        defaults.set("not-a-layout", forKey: KeyboardLayoutSettingsKey.layoutStyle)
        XCTAssertEqual(KeyboardLayoutPreviewSelection.loaded(from: defaults), .twentySixKey)
        XCTAssertEqual(KeyboardLayoutPreviewSelection.loaded(from: nil), .twentySixKey)
    }

    @MainActor
    func testCaseBoldAndSizeRestylePreviewFacesWithoutDigitsInHeightCopy() {
        let upper = CharacterKeyStyle(size: 22, bold: true, chinese26: .upper, chinese9: .upper, english26: .upper)
        let lower = CharacterKeyStyle(size: 13, bold: false, chinese26: .lower, chinese9: .lower, english26: .lower)
        XCTAssertEqual(KeyboardPreviewCatalog.keyfaces(layout: .twentySixKey, style: upper).first?.first, "Q")
        XCTAssertEqual(KeyboardPreviewCatalog.keyfaces(layout: .twentySixKey, style: lower).first?.first, "q")
        XCTAssertEqual(KeyboardPreviewCatalog.englishSample(style: upper), "A")
        XCTAssertEqual(KeyboardPreviewCatalog.englishSample(style: lower), "a")
        XCTAssertNotEqual(upper.bold, lower.bold)
        XCTAssertNotEqual(upper.size, lower.size)

        let nineLower = KeyboardPreviewCatalog.keyfaces(layout: .nineKey, style: lower).flatMap { $0 }
        XCTAssertTrue(nineLower.contains("abc"))
        XCTAssertTrue(nineLower.contains("wxyz"))
        let nineUpper = KeyboardPreviewCatalog.keyfaces(layout: .nineKey, style: upper).flatMap { $0 }
        XCTAssertTrue(nineUpper.contains("ABC"))
        XCTAssertTrue(nineUpper.contains("WXYZ"))
        XCTAssertEqual(KeyboardPreviewCatalog.pathSegments, ["ni", "hao"])
        XCTAssertEqual(KeyboardPreviewCopy.composition, "ni hao")
        XCTAssertEqual(KeyboardPreviewCopy.candidates, ["你", "好", "你好"])

        let visible = KeyboardPreviewCopy.heightPagePhrases + KeyboardPreviewCatalog.heightRows.flatMap { $0 }
        for text in visible {
            XCTAssertNil(text.rangeOfCharacter(from: .decimalDigits), text)
            XCTAssertFalse(text.localizedCaseInsensitiveContains("pt"), text)
        }
        let joined = visible.joined(separator: " ")
        XCTAssertFalse(joined.contains("universe-keyboard:height-adjustment"))
    }

    /// The hub is a two-row navigation layer; the two subpages own the live preview
    /// surface and the tab-bar visibility they toggle on appear / disappear.
    ///
    /// The structural facts are read off the view values themselves (`Mirror`) instead of
    /// off the page sources: the hub carries no tab-bar state and no preview session, each
    /// subpage carries both, and the height page keeps the system-frame and exit observers
    /// that land the guide on the real keyboard top.
    @MainActor
    func testSubpagesHideTheTabBarAndTheHubDoesNot() {
        XCTAssertEqual(KeyboardPreviewCopy.hubTitle, "键盘外观")
        XCTAssertEqual(KeyboardPreviewCopy.heightTitle, "键盘高度")
        XCTAssertEqual(KeyboardPreviewCopy.styleTitle, "候选字大小与字符键样式")

        let hub = KeyboardAppearanceSettingsView()
        XCTAssertFalse(
            storesValue(of: hub, named: "hidesTabBar", of: Bool.self),
            "hub 只是导航层，不得隐藏 Tab Bar")
        XCTAssertFalse(
            storesValue(of: hub, named: "previewSession", of: KeyboardHeightAdjustmentPageSession.self),
            "hub 不承载预览键盘")

        let height = KeyboardHeightSettingsView()
        let style = CandidateAndKeyStyleSettingsView(anchor: "style.size")
        for page in [height as Any, style as Any] {
            XCTAssertTrue(
                storesValue(of: page, named: "hidesTabBar", of: Bool.self),
                "子页必须自己管理 Tab Bar 可见性（进入收起、离开交还）")
            XCTAssertTrue(
                storesValue(of: page, named: "previewSession", of: KeyboardHeightAdjustmentPageSession.self),
                "子页必须用隐藏输入宿主唤出真实键盘")
        }

        // HEIGHT-DRAG-FOLLOW-106: 拖动在扩展内单表面完成，主 App 不再镜像
        // 虚线与把手，因此页面没有系统 frame 观察者与重复拖动管线。
        XCTAssertFalse(
            storesValue(of: height, named: "keyboard", of: SystemKeyboardFrameObserver.self),
            "高度子页不再为第二个拖动面观察系统键盘 frame")
        XCTAssertTrue(
            storesValue(of: height, named: "exitMonitor", of: KeyboardHeightPageExitMonitor.self),
            "取消 / 确认必须能把 App 带回上一页")
        XCTAssertFalse(
            storesValue(of: height, named: "pipeline", of: KeyboardHeightPreviewPipeline.self),
            "高度子页不再保留重复的拖动草稿与提交闸门")
        XCTAssertFalse(KeyboardHeightSettingsCopy.fullAccessExplanation.isEmpty)

        // 样式子页：预览布局只走预览键，不写布局/方案绑定。
        XCTAssertTrue(
            storesValue(of: style, named: "previewLayout", of: KeyboardLayoutStyle.self),
            "样式子页必须记住预览布局")
        XCTAssertEqual(style.scrollAnchor, "style.size", "样式子页必须按锚点滚动到对应控件")

        XCTAssertEqual(KeyboardPreviewNotification.heightKey, "keyboard_settings_preview_row_height")
        XCTAssertEqual(KeyboardPreviewNotification.layoutKey, "keyboard_settings_preview_layout")

        XCTAssertEqual(KeyboardPreviewCopy.caseChinese26, "中文 26 键键面显示")
        XCTAssertEqual(KeyboardPreviewCopy.caseChinese9, "中文九宫格键面显示")
        XCTAssertEqual(KeyboardPreviewCopy.caseEnglish26, "英文 26 键键面显示")
        XCTAssertEqual(KeyboardPreviewCopy.resetSheetTitle, "重置键盘高度？")
    }

    @MainActor
    func testSharedSurfaceRestylesKeysAndNeverCallsServices() {
        let spy = PreviewServiceSpy()
        let upper = sampleSnapshot(chinese26: .upper)
        let host = KeyboardPreviewHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 280))
        host.apply(PreviewEnvironment(snapshot: upper, spy: spy))
        XCTAssertEqual(host.surface.button(identifier: "q")?.title(for: .normal), "Q")
        XCTAssertEqual(host.surface.button(identifier: "a")?.title(for: .normal), "A")
        XCTAssertNil(host.surface.button(identifier: "english-sample"))

        host.apply(PreviewEnvironment(snapshot: sampleSnapshot(chinese26: .lower, english26: .lower), spy: spy))
        XCTAssertEqual(host.surface.button(identifier: "q")?.title(for: .normal), "q")
        XCTAssertEqual(host.surface.button(identifier: "a")?.title(for: .normal), "a")
        XCTAssertEqual(spy.serviceCalls, 0)
        XCTAssertEqual(spy.keyActions, 0)
        XCTAssertEqual(spy.candidateActions, 0)
        XCTAssertFalse(host.surface.button(identifier: "q")?.isUserInteractionEnabled ?? true)

        host.layoutIfNeeded()
        let hit = host.hitTest(CGPoint(x: 30, y: 40), with: nil)
        XCTAssertTrue(hit === host.shield)
    }

    @MainActor
    func testResetConfirmationRemovesTheKeyOnceAndWritesNoRowHeight() {
        let suite = "height-reset-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(52.0, forKey: KeyboardAppearanceHeightDraft.key)
        var draft = KeyboardAppearanceHeightDraft()
        XCTAssertFalse(draft.confirmReset(sceneHeight: 844, sceneWidth: 390, defaults: nil))
        XCTAssertEqual(defaults.double(forKey: KeyboardAppearanceHeightDraft.key), 52.0)
        XCTAssertTrue(draft.confirmReset(sceneHeight: 844, sceneWidth: 390, defaults: defaults))
        XCTAssertNil(defaults.object(forKey: KeyboardAppearanceHeightDraft.key))
        XCTAssertFalse(draft.confirmReset(sceneHeight: 0, sceneWidth: 390, defaults: defaults))
    }

    private func sampleSnapshot(
        chinese26: CharacterKeyStyle.ChineseCase,
        english26: CharacterKeyStyle.EnglishCase = .upper
    ) -> KeyboardPreviewSnapshot {
        let style = CharacterKeyStyle(
            size: 17,
            bold: false,
            chinese26: chinese26,
            chinese9: .upper,
            english26: english26)
        return KeyboardPreviewSnapshot(
            layout: .twentySixKey,
            rowHeight: 42,
            interfaceStyle: .light,
            candidateTier: 17,
            keyStyle: style,
            shiftActive: false,
            composition: KeyboardPreviewSnapshot.sampleComposition,
            candidates: KeyboardPreviewSnapshot.sampleCandidates,
            paths: [],
            metrics: KeyboardKeyMetrics(
                characterPointSize: 17, functionPointSize: 15, spacePointSize: 14, symbolPointSize: 22,
                cornerRadius: 9, bold: false, rowHeight: 42, horizontalSpacing: 6, verticalSpacing: 8,
                groupSpacing: 10, liquidGlassEnabled: false),
            accessibilityLabel: KeyboardPreviewSnapshot.accessibilityDescription
        )
    }

    @MainActor
    func testPreviewWidthStaysIndependentOfDrag() {
        XCTAssertEqual(KeyboardAppearanceHeightDraft.previewWidth(screenWidth: 390), 390 - AppSpacing.screen * 2)
        var draft = KeyboardAppearanceHeightDraft()
        draft.lockWidth(screenWidth: 390)
        let width = draft.previewWidth
        draft.beginDrag()
        draft.updateDrag(translation: CGSize(width: 240, height: -30), sceneHeight: 844)
        XCTAssertEqual(draft.previewWidth, width)
        XCTAssertNotEqual(draft.previewHeight, KeyboardAppearanceHeightDraft.minimumPreviewHeight)
    }

    /// Whether the view stores a property `named` whose wrapped value is of `type`.
    ///
    /// SwiftUI keeps `@State` either as `State<T>` (assigned in `init`) or as a lazy
    /// wrapper, and the stored label carries the wrapper's underscores; both spellings
    /// are matched here. This reads the page's real members — and the real wrapped types
    /// — instead of its source text.
    private func storesValue(of view: Any, named name: String, of type: Any.Type) -> Bool {
        let wanted = String(describing: type)
        for child in Mirror(reflecting: view).children {
            guard let label = child.label, label.drop(while: { $0 == "_" }) == name[...] else {
                continue
            }
            if String(describing: Swift.type(of: child.value)).contains(wanted) { return true }
        }
        return false
    }
}
