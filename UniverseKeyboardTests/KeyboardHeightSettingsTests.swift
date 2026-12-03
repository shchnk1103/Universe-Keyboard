import KeyboardCore
import UIKit
import XCTest

@testable import Universe_Keyboard

nonisolated final class KeyboardHeightSettingsTests: XCTestCase {
    @MainActor
    func testDraftOnlyWritesOnSuccessfulCommitAndRestoresAfterFailures() throws {
        let suite = "height-draft-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var draft = KeyboardAppearanceHeightDraft()
        draft.wellHeight = 160
        XCTAssertNil(defaults.object(forKey: KeyboardAppearanceHeightDraft.key))
        XCTAssertTrue(draft.commit(sceneHeight: 844, defaults: defaults))
        XCTAssertEqual(defaults.integer(forKey: KeyboardAppearanceHeightDraft.key), 78)
        draft.wellHeight = 80
        XCTAssertFalse(draft.commit(sceneHeight: .nan, defaults: defaults))
        XCTAssertEqual(draft.wellHeight, 160)
        XCTAssertEqual(defaults.integer(forKey: KeyboardAppearanceHeightDraft.key), 78)
        draft.wellHeight = 120
        XCTAssertFalse(draft.commit(sceneHeight: 535, defaults: defaults))
        XCTAssertEqual(draft.wellHeight, 160)
        XCTAssertFalse(draft.commit(sceneHeight: 844, defaults: nil))
        XCTAssertEqual(draft.wellHeight, 160)
        draft.wellHeight = 120
        XCTAssertTrue(draft.commit(sceneHeight: 800, defaults: defaults))
        XCTAssertEqual(defaults.integer(forKey: KeyboardAppearanceHeightDraft.key), 57)
    }

    /// Acceptance case `geometry-change-during-drag` (doc-r2 verification list).
    ///
    /// The drag copy is only good for the geometry the page was laid out with; the
    /// commit must re-derive the row-height cap from the scene height in effect at
    /// finger-up, and must cancel (restoring the last committed preview) when that
    /// geometry is unusable.
    @MainActor
    func testGeometryChangeDuringDragRecomputesCapAndRejectsInvalidGeometry() throws {
        let suite = "height-drag-geometry-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = KeyboardAppearanceHeightDraft.key
        // The draggable well must keep spanning the 80...160 the row-height mapping reads.
        XCTAssertEqual(KeyboardAppearanceHeightDraft.minimumWellHeight, 80)
        XCTAssertEqual(KeyboardAppearanceHeightDraft.maximumWellHeight, 160)

        var draft = KeyboardAppearanceHeightDraft()
        draft.restore(120)
        XCTAssertTrue(draft.commit(sceneHeight: 844, defaults: defaults))
        XCTAssertEqual(defaults.integer(forKey: key), 59, "844pt 屏高下的基线行高")

        // Finger down at 844, dragged from 120 to the top of the well.
        draft.beginDrag()
        draft.updateDrag(translation: 40)
        XCTAssertEqual(draft.wellHeight, 160)
        XCTAssertEqual(defaults.integer(forKey: key), 59, "拖拽过程中不得改变已保存值")

        // The window shrinks before the finger lifts: the cap follows the new geometry.
        XCTAssertTrue(draft.endDrag(sceneHeight: 600, defaults: defaults))
        XCTAssertEqual(
            defaults.integer(forKey: key), 48,
            "提交时必须按当前 600pt 屏高重算上限，而不是沿用起拖时的 844pt")
        XCTAssertEqual(
            defaults.integer(forKey: key),
            try KeyboardHeightSettings.rowHeight(wellHeight: 160, sceneHeight: 600),
            "写入值必须等于当前几何下的映射结果")
        XCTAssertNotEqual(
            defaults.integer(forKey: key),
            try KeyboardHeightSettings.rowHeight(wellHeight: 160, sceneHeight: 844),
            "起拖时的几何不得决定提交结果")

        // A second drag that ends on unusable geometry cancels and restores the preview.
        draft.beginDrag()
        draft.updateDrag(translation: -80)
        XCTAssertEqual(draft.wellHeight, 80)
        XCTAssertFalse(draft.endDrag(sceneHeight: 0, defaults: defaults))
        XCTAssertEqual(draft.wellHeight, 160, "几何不可用时必须回到上次提交的预览")
        XCTAssertEqual(defaults.integer(forKey: key), 48, "几何不可用时不得改写已保存值")
        XCTAssertFalse(draft.isDragging)
    }

    /// Acceptance case `no-write-before-finger-up` (doc-r2 verification list).
    ///
    /// Continuous drag updates only move the preview; the single write happens on the
    /// finger-up commit, so an interrupted drag cannot leave a half-finished value.
    @MainActor
    func testContinuousDragWritesNothingBeforeFingerUpCommit() throws {
        let suite = "height-drag-nowrite-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = KeyboardAppearanceHeightDraft.key

        var draft = KeyboardAppearanceHeightDraft()
        draft.restore(120)
        draft.beginDrag()
        var previews: [CGFloat] = []
        for step in stride(from: -300.0, through: 300.0, by: 25.0) {
            draft.updateDrag(translation: CGFloat(step))
            previews.append(draft.wellHeight)
            XCTAssertNil(
                defaults.object(forKey: key),
                "位移 \(step) 时仍属于连续拖拽，不得写入 UserDefaults")
            XCTAssertTrue(draft.isDragging)
        }
        XCTAssertEqual(try XCTUnwrap(previews.min()), KeyboardAppearanceHeightDraft.minimumWellHeight)
        XCTAssertEqual(try XCTUnwrap(previews.max()), KeyboardAppearanceHeightDraft.maximumWellHeight)

        // Finger up: exactly one write, mapped from the final preview.
        XCTAssertTrue(draft.endDrag(sceneHeight: 844, defaults: defaults))
        XCTAssertEqual(defaults.integer(forKey: key), 78)
        XCTAssertFalse(draft.isDragging)

        // A drag that never reaches finger-up leaves the committed value alone.
        draft.beginDrag()
        draft.updateDrag(translation: -200)
        XCTAssertEqual(draft.wellHeight, KeyboardAppearanceHeightDraft.minimumWellHeight)
        XCTAssertEqual(defaults.integer(forKey: key), 78, "未抬手不得改写上一次提交的值")
    }

    @MainActor
    func testEntryAndSearchUseHeightDestinationAndFixedFullAccessCopy() throws {
        let entries = SettingsSearchCatalog.all.filter { $0.id == "keyboardHeight" }
        XCTAssertEqual(entries.count, 1)
        let item = try XCTUnwrap(entries.first)
        XCTAssertEqual(item.destination, .keyboardHeight)
        XCTAssertEqual(item.id, "keyboardHeight")
        XCTAssertEqual(item.title, "键盘高度")
        XCTAssertEqual(KeyboardHeightSettingsCopy.title, item.title)
        XCTAssertEqual(
            KeyboardHeightSettingsCopy.fullAccessExplanation,
            "开启完全访问可让设置更可靠；未开启也能调节并保存。")
        for query in ["键盘高度", "行高", "height"] {
            XCTAssertTrue(SettingsSearchCatalog.matches(query: query).contains(item))
        }
        XCTAssertEqual(Set(SettingsSearchCatalog.all.map(\.id)).count, SettingsSearchCatalog.all.count)
        XCTAssertNil(KeyboardHeightSettingsCopy.instructions.rangeOfCharacter(from: .decimalDigits))
    }

    @MainActor
    func testEachPageEntryGetsFreshMarkerButRedrawKeepsItStable() throws {
        let session = KeyboardHeightAdjustmentPageSession()
        XCTAssertNil(session.marker)
        session.beginIfNeeded()
        let first = try XCTUnwrap(session.marker)
        let prefix = "universe-keyboard:height-adjustment:v1:"
        XCTAssertTrue(first.hasPrefix(prefix))
        XCTAssertNotNil(UUID(uuidString: String(first.dropFirst(prefix.count))))
        session.beginIfNeeded()
        XCTAssertEqual(session.marker, first)
        session.end()
        XCTAssertNil(session.marker)
        session.beginIfNeeded()
        XCTAssertNotEqual(session.marker, first)
        let secondPage = KeyboardHeightAdjustmentPageSession()
        secondPage.beginIfNeeded()
        XCTAssertNotEqual(secondPage.marker, session.marker)
    }

    @MainActor
    func testInvisibleFieldHidesTextCaretSelectionAndAccessibility() {
        let host = KeyboardHeightInputHostView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        host.update(marker: marker())
        host.layoutIfNeeded()
        let field = host.textField
        XCTAssertTrue(host.accessibilityElementsHidden)
        XCTAssertFalse(host.isAccessibilityElement)
        XCTAssertTrue(field.accessibilityElementsHidden)
        XCTAssertFalse(field.isAccessibilityElement)
        XCTAssertNil(field.accessibilityValue)
        XCTAssertEqual(field.textColor, .clear)
        XCTAssertEqual(field.tintColor, .clear)
        XCTAssertEqual(field.borderStyle, .none)
        XCTAssertFalse(field.isHidden)
        XCTAssertTrue(field.isEnabled)
        XCTAssertFalse(field.isSecureTextEntry)
        XCTAssertFalse(host.point(inside: .zero, with: nil))
        XCTAssertEqual(field.caretRect(for: field.endOfDocument), .zero)
        if let range = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument) {
            XCTAssertTrue(field.selectionRects(for: range).isEmpty)
        } else {
            XCTFail("Expected the synthetic marker range")
        }
        XCTAssertFalse(field.canPerformAction(#selector(UIResponderStandardEditActions.copy(_:)), withSender: nil))
    }

    @MainActor
    func testMarkerIsPreparedBeforeFocusAndCannotBeEditedByUserInput() {
        let host = HeightInputFocusSpy()
        let token = marker()
        host.update(marker: token)
        XCTAssertEqual(host.textField.text, token)
        XCTAssertEqual(host.focusRequests, 0)
        XCTAssertFalse(
            host.textField(
                host.textField, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "x"))
        XCTAssertEqual(host.textField.text, token)
        host.stop()
        XCTAssertNil(host.marker)
        XCTAssertTrue(host.textField.text?.isEmpty != false)
        XCTAssertFalse(host.textField.isFirstResponder)
    }

    @MainActor
    func testWindowAttachmentRequestsFocusOnceAndUpdateDoesNotReopen() async {
        let host = HeightInputFocusSpy()
        let token = marker()
        host.update(marker: token)
        let window = attach(host)
        defer { host.stop(); window.isHidden = true }
        await waitForFocus(host, count: 1)
        host.update(marker: token)
        await Task.yield()
        XCTAssertEqual(host.focusRequests, 1)
        XCTAssertEqual(host.markerAtFocus, token)
        host.stop()
        host.update(marker: token)
        await Task.yield()
        XCTAssertEqual(host.focusRequests, 1)
        host.update(marker: marker())
        await waitForFocus(host, count: 2)
        XCTAssertEqual(host.focusRequests, 2)
    }

    @MainActor
    func testEndAndDismantleCancelPendingFocusAndClearMarker() async {
        let session = KeyboardHeightAdjustmentPageSession()
        let host = HeightInputFocusSpy()
        session.inputHost = host
        session.beginIfNeeded()
        let window = attach(host)
        defer { window.isHidden = true }
        session.end()
        await Task.yield()
        XCTAssertNil(session.marker)
        XCTAssertNil(host.marker)
        XCTAssertEqual(host.focusRequests, 0)
        XCTAssertTrue(host.textField.text?.isEmpty != false)
        host.update(marker: marker())
        KeyboardHeightInputHost.dismantleUIView(host, coordinator: ())
        await Task.yield()
        XCTAssertNil(host.marker)
        XCTAssertEqual(host.focusRequests, 0)
    }

    @MainActor
    func testWindowRemovalStopsInputWithoutWaitingForSwiftUI() async {
        let host = HeightInputFocusSpy()
        host.update(marker: marker())
        let window = attach(host)
        defer { window.isHidden = true }
        await waitForFocus(host, count: 1)
        host.removeFromSuperview()
        XCTAssertNil(host.marker)
        XCTAssertTrue(host.textField.text?.isEmpty != false)
        XCTAssertFalse(host.textField.isFirstResponder)
    }

    @MainActor
    func testExplicitReopenUsesNewMarkerAndCloseClearsHostSynchronously() throws {
        let session = KeyboardHeightAdjustmentPageSession()
        let host = HeightInputFocusSpy()
        session.inputHost = host
        session.beginIfNeeded()
        let first = try XCTUnwrap(session.marker)
        XCTAssertEqual(host.textField.text, first)
        session.reopen()
        XCTAssertNotEqual(session.marker, first)
        XCTAssertEqual(host.textField.text, session.marker)
        session.end()
        XCTAssertNil(session.marker)
        XCTAssertNil(host.marker)
        XCTAssertTrue(host.textField.text?.isEmpty != false)
    }

    @MainActor
    private func marker() -> String {
        KeyboardHeightSettingsCopy.markerPrefix + UUID().uuidString
    }

    @MainActor
    private func attach(_ host: UIView) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(host)
        host.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        window.isHidden = false
        return window
    }

    @MainActor
    private func waitForFocus(_ host: HeightInputFocusSpy, count: Int) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while host.focusRequests < count, clock.now < deadline { await Task.yield() }
        XCTAssertEqual(host.focusRequests, count)
    }
}

@MainActor
private final class HeightInputFocusSpy: KeyboardHeightInputHostView {
    var focusRequests = 0
    var markerAtFocus: String?
    override func requestInputFocus() {
        focusRequests += 1
        markerAtFocus = textField.text
    }
}
