import KeyboardCore
import KeyboardPreviewUI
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

    @MainActor
    func testSubpagesHideTheTabBarAndTheHubDoesNot() throws {
        XCTAssertEqual(KeyboardPreviewCopy.hubTitle, "键盘外观")
        XCTAssertEqual(KeyboardPreviewCopy.heightTitle, "键盘高度")
        XCTAssertEqual(KeyboardPreviewCopy.styleTitle, "候选字大小与字符键样式")
        let hub = try source("Universe Keyboard/Views/Settings/KeyboardAppearanceSettingsView.swift")
        let height = try source("Universe Keyboard/Views/Settings/KeyboardHeightSettingsView.swift")
        let style = try source("Universe Keyboard/Views/Settings/CandidateAndKeyStyleSettingsView.swift")
        XCTAssertTrue(hub.contains("KeyboardPreviewCopy.heightTitle"))
        XCTAssertTrue(hub.contains("KeyboardPreviewCopy.styleTitle"))
        XCTAssertTrue(hub.contains("KeyboardPreviewCopy.hubTitle"))
        XCTAssertTrue(hub.contains("KeyboardHeightSettingsView()"))
        XCTAssertTrue(hub.contains("CandidateAndKeyStyleSettingsView()"))
        XCTAssertFalse(hub.contains("for: .tabBar"), "hub 不得隐藏 Tab Bar")

        for page in [height, style] {
            XCTAssertTrue(page.contains("for: .tabBar"))
            XCTAssertTrue(page.contains(".hidden"))
            XCTAssertTrue(page.contains(".visible"))
            XCTAssertTrue(page.contains("onDisappear"))
            XCTAssertTrue(page.contains("hidesTabBar = false"))
        }
        // 页面本身不再自带拖动条：把手、虚线目标线都在窗口层，和键盘同生同灭。
        XCTAssertFalse(height.contains("DragGesture"))
        XCTAssertFalse(height.contains("KeyboardHeightDragHitStrip"))
        XCTAssertTrue(height.contains("KeyboardHeightDragIndicator"))
        XCTAssertTrue(height.contains("SystemKeyboardFrameObserver"))
        XCTAssertTrue(height.contains("KeyboardHeightPageExitMonitor"))
        XCTAssertTrue(height.contains("KeyboardHeightSettingsCopy.fullAccessExplanation"))
        XCTAssertTrue(height.contains("KeyboardHeightInputHost"))
        XCTAssertTrue(height.contains("KeyboardPreviewNotification.heightKey"))
        XCTAssertTrue(style.contains("KeyboardHeightInputHost"))
        XCTAssertTrue(style.contains("KeyboardPreviewNotification.layoutKey"))
        XCTAssertTrue(style.contains("LabeledContent"))
        XCTAssertTrue(style.contains(".labelsHidden()"))
        XCTAssertFalse(style.contains("KeyboardLayoutSettingsKey.layoutStyle"))
        XCTAssertFalse(style.contains("schemeBinding"))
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

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }
}
