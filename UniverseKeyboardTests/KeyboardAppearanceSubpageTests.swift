import KeyboardCore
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
        XCTAssertEqual(height.components(separatedBy: "DragGesture").count - 1, 1)
        XCTAssertTrue(height.contains("KeyboardHeightDragHitStrip"))
        XCTAssertTrue(height.contains("minimumHitStripHeight"))
        XCTAssertTrue(height.contains("KeyboardHeightSettingsCopy.fullAccessExplanation"))
        XCTAssertTrue(style.contains("allowsHitTesting(false)"))
        XCTAssertFalse(style.contains("KeyboardLayoutSettingsKey.layoutStyle"))
        XCTAssertFalse(style.contains("schemeBinding"))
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
