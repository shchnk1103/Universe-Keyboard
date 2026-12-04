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

    /// r2 numeric cases stay on `rowHeight`: 80/120/160 at scene 844 map to 40/59/78.
    @MainActor
    func testRowHeightWellMappingAt844() throws {
        XCTAssertEqual(try KeyboardHeightSettings.rowHeight(wellHeight: 80, sceneHeight: 844), 40)
        XCTAssertEqual(try KeyboardHeightSettings.rowHeight(wellHeight: 120, sceneHeight: 844), 59)
        XCTAssertEqual(try KeyboardHeightSettings.rowHeight(wellHeight: 160, sceneHeight: 844), 78)
        XCTAssertEqual(KeyboardAppearanceHeightDraft.minimumWellHeight, 80)
        XCTAssertEqual(KeyboardAppearanceHeightDraft.maximumWellHeight, 160)
    }

    /// Drag moves the preview only. Confirm writes the integer resolved at tap time.
    @MainActor
    func testDragDoesNotWriteAndConfirmWritesResolvedInteger() throws {
        let suite = "height-drag-confirm-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = KeyboardAppearanceHeightDraft.key
        var draft = KeyboardAppearanceHeightDraft()
        let bounds = try XCTUnwrap(KeyboardAppearanceHeightDraft.previewBounds(sceneHeight: 844))
        draft.lockWidth(screenWidth: 390)
        let width = draft.previewWidth

        draft.beginDrag()
        draft.updateDrag(translation: CGSize(width: 180, height: 0), sceneHeight: 844)
        XCTAssertEqual(draft.previewHeight, bounds.lowerBound, "纯水平位移不得改变预览高度")
        XCTAssertEqual(draft.previewWidth, width)
        draft.updateDrag(translation: CGSize(width: 180, height: -2_000), sceneHeight: 844)
        XCTAssertEqual(draft.previewHeight, bounds.upperBound)
        XCTAssertEqual(draft.previewWidth, width, "拖拽不得改变预览宽度")
        XCTAssertNil(defaults.object(forKey: key), "拖拽过程不得写入")
        draft.endDrag(sceneHeight: 844)
        XCTAssertNil(defaults.object(forKey: key), "松手仍不得写入")
        XCTAssertFalse(draft.isDragging)

        XCTAssertTrue(draft.confirm(sceneHeight: 844, defaults: defaults))
        let written = try XCTUnwrap(defaults.object(forKey: key) as? Int)
        XCTAssertEqual(written, 78)
        XCTAssertEqual(written, try KeyboardHeightSettings.rowHeight(wellHeight: 160, sceneHeight: 844))
        XCTAssertEqual(try KeyboardHeightSettings.rowHeight(wellHeight: 80, sceneHeight: 844), 40)
        XCTAssertEqual(try KeyboardHeightSettings.rowHeight(wellHeight: 120, sceneHeight: 844), 59)

        // A later confirm uses the scene height at tap time, not the scene from the drag.
        draft.previewHeight = bounds.upperBound
        XCTAssertTrue(draft.confirm(sceneHeight: 600, defaults: defaults))
        XCTAssertEqual(defaults.object(forKey: key) as? Int, 48)
        XCTAssertEqual(
            defaults.object(forKey: key) as? Int,
            try KeyboardHeightSettings.rowHeight(wellHeight: 160, sceneHeight: 600))
    }

    @MainActor
    func testCancelAndFailedConfirmLeaveStorageAndCommittedPreview() throws {
        let suite = "height-cancel-fail-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = KeyboardAppearanceHeightDraft.key
        var draft = KeyboardAppearanceHeightDraft()
        let bounds = try XCTUnwrap(KeyboardAppearanceHeightDraft.previewBounds(sceneHeight: 844))
        draft.previewHeight = bounds.upperBound
        XCTAssertTrue(draft.confirm(sceneHeight: 844, defaults: defaults))
        XCTAssertEqual(defaults.object(forKey: key) as? Int, 78)
        let committed = draft.previewHeight

        draft.previewHeight = bounds.lowerBound
        draft.cancel()
        XCTAssertEqual(draft.previewHeight, committed)
        XCTAssertEqual(defaults.object(forKey: key) as? Int, 78)

        draft.previewHeight = bounds.lowerBound
        XCTAssertFalse(draft.confirm(sceneHeight: .nan, defaults: defaults))
        XCTAssertEqual(draft.previewHeight, committed)
        XCTAssertEqual(defaults.object(forKey: key) as? Int, 78)
        XCTAssertFalse(draft.confirm(sceneHeight: 535, defaults: defaults))
        XCTAssertEqual(draft.previewHeight, committed)
        XCTAssertEqual(defaults.object(forKey: key) as? Int, 78)
        XCTAssertFalse(draft.confirm(sceneHeight: 844, defaults: nil))
        XCTAssertEqual(draft.previewHeight, committed)
        XCTAssertEqual(defaults.object(forKey: key) as? Int, 78)
        XCTAssertEqual(
            KeyboardHeightSettingsCopy.fullAccessExplanation,
            "开启完全访问可让设置更可靠；未开启也能调节并保存。")
    }

    @MainActor
    func testResetRemovesAppGroupKeyWithoutWriting45() throws {
        let suite = "height-reset-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = KeyboardAppearanceHeightDraft.key
        defaults.set(78, forKey: key)
        var draft = KeyboardAppearanceHeightDraft()
        draft.reset(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertNotEqual(defaults.object(forKey: key) as? Int, 45)
        XCTAssertNil(defaults.object(forKey: key) as? String)
    }

    @MainActor
    func testHitStripAnnouncesOnlyDirectionOrBoundaryAndDoesNotWrite() throws {
        let suite = "height-announce-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var draft = KeyboardAppearanceHeightDraft()
        let bounds = try XCTUnwrap(KeyboardAppearanceHeightDraft.previewBounds(sceneHeight: 844))
        draft.previewHeight = bounds.lowerBound
        XCTAssertEqual(draft.adjust(increased: false, sceneHeight: 844), "已到边界")
        XCTAssertEqual(draft.adjust(increased: true, sceneHeight: 844), "已调高")
        draft.previewHeight = bounds.upperBound
        XCTAssertEqual(draft.adjust(increased: true, sceneHeight: 844), "已到边界")
        XCTAssertEqual(draft.adjust(increased: false, sceneHeight: 844), "已调低")
        XCTAssertNil(defaults.object(forKey: KeyboardAppearanceHeightDraft.key))
        for phrase in [
            KeyboardHeightAdjustmentAnnouncement.raised, KeyboardHeightAdjustmentAnnouncement.lowered,
            KeyboardHeightAdjustmentAnnouncement.boundary,
        ] {
            XCTAssertNil(phrase.rangeOfCharacter(from: .decimalDigits))
        }
    }

    // MARK: - human-verify #1 / #6 的页面侧接线

    /// 键盘出现 / 移动 / 收起的系统通知就是“指示器该不该显示”的唯一判据。
    @MainActor
    func testSystemKeyboardFrameTracksShowChangeAndHide() async {
        let center = NotificationCenter()
        let observer = SystemKeyboardFrameObserver(center: center)
        XCTAssertNil(observer.frame)
        observer.start()

        let shown = CGRect(x: 0, y: 590, width: 390, height: 254)
        center.post(
            name: UIResponder.keyboardWillShowNotification, object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: shown])
        await waitUntil { observer.frame == shown }

        let moved = CGRect(x: 0, y: 458, width: 390, height: 386)
        center.post(
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: moved])
        await waitUntil { observer.frame == moved }

        center.post(name: UIResponder.keyboardWillHideNotification, object: nil)
        await waitUntil { observer.frame == nil }

        observer.stop()
        center.post(
            name: UIResponder.keyboardWillShowNotification, object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: shown])
        await waitUntil { observer.frame == nil }
    }

    /// 取消 / 确认的终态记录把页面弹回上一页；同一页面只弹一次，旧记录不会误触新页面。
    @MainActor
    func testExitMonitorDismissesOnlyForFreshUserExitRecords() throws {
        let suite = "height-page-exit-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 上一次进入留下的旧记录不能把新页面立刻弹走。
        KeyboardPreviewHeightExit(reason: "cancelled").publish(defaults: defaults)
        let monitor = KeyboardHeightPageExitMonitor(defaults: defaults)
        var dismissals = 0
        monitor.onDismiss = { dismissals += 1 }
        monitor.start()
        monitor.handleSignal()
        XCTAssertEqual(dismissals, 0, "进入页面时已有的记录属于历史")

        KeyboardPreviewHeightExit(reason: "confirmed").publish(defaults: defaults)
        monitor.handleSignal()
        XCTAssertEqual(dismissals, 1)
        monitor.handleSignal()
        XCTAssertEqual(dismissals, 1, "同一页面只返回一次")
        monitor.stop()

        // 被动收尾不是用户请求；下一次进入也不会被它弹走。
        let passive = KeyboardHeightPageExitMonitor(defaults: defaults)
        var passiveDismissals = 0
        passive.onDismiss = { passiveDismissals += 1 }
        passive.start()
        KeyboardPreviewHeightExit(reason: "disappeared").publish(defaults: defaults)
        passive.handleSignal()
        XCTAssertEqual(passiveDismissals, 0)
        passive.stop()
    }

    /// 记录编解码：token 与原因逐字往返，坏数据一律视为没有记录。
    @MainActor
    func testExitRecordRoundTripsAndRejectsMalformedValues() {
        let record = KeyboardPreviewHeightExit(reason: "cancelled")
        XCTAssertEqual(KeyboardPreviewHeightExit(encoded: record.encoded), record)
        XCTAssertTrue(record.dismissesPage)
        XCTAssertFalse(KeyboardPreviewHeightExit(reason: "pageLeft").dismissesPage)
        for bad in [nil, "", "cancelled", "cancelled#", "#token", "cancelled#not-a-uuid", "a#b#c"] as [String?] {
            XCTAssertNil(KeyboardPreviewHeightExit(encoded: bad))
        }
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
        XCTAssertNotNil(field.textInputContextIdentifier)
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

    /// 拖动坐标：只取竖直位移、向上拉高、按真实屏幕高度夹紧，抬手后不再是拖动态。
    @MainActor
    func testDragMapsVerticalTranslationOntoRealSceneBounds() {
        var draft = KeyboardAppearanceHeightDraft()
        draft.lockWidth(screenWidth: 390)
        draft.adoptScene(sceneHeight: 844, defaults: nil)
        let start = draft.previewHeight
        XCTAssertGreaterThan(start, 0)

        draft.beginDrag()
        draft.updateDrag(translation: CGSize(width: 999, height: -30), sceneHeight: 844)
        XCTAssertEqual(draft.previewHeight, start + 30, accuracy: 0.5, "横向位移被忽略，上拉 30 点应加 30")
        draft.updateDrag(translation: CGSize(width: 0, height: 5_000), sceneHeight: 844)
        let bounds = KeyboardAppearanceHeightDraft.previewBounds(sceneHeight: 844)
        XCTAssertEqual(draft.previewHeight, bounds?.lowerBound, "下拉不能低于最小预览高度")

        draft.endDrag(sceneHeight: 844)
        XCTAssertFalse(draft.isDragging)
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

    /// 通知投递到主队列，等条件成立即可，不引入固定 sleep。
    @MainActor
    private func waitUntil(_ condition: () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !condition(), clock.now < deadline { await Task.yield() }
        XCTAssertTrue(condition())
    }

    // MARK: - human-verify #1 / #2：虚线贴住真实键盘顶

    /// 键盘自报「26 键：行高 63、总高 326」后，预览高度必须正好等于真实键盘高度。
    ///
    /// 页面默认按九键 108 记 chrome，26 键真实 chrome 是 74；只采纳行高不改 chrome 时，
    /// 虚线会系统性高出一条路径条（34pt），这就是「重置后虚线回不到键盘顶」的根因。
    @MainActor
    func testReportedTotalHeightCorrectsChromeAndLandsPreviewOnTheKeyboardTop() {
        let sceneHeight: Double = 874
        var draft = KeyboardAppearanceHeightDraft()
        draft.lockWidth(screenWidth: 402)
        draft.adoptScene(sceneHeight: sceneHeight, defaults: nil)
        XCTAssertEqual(draft.chrome, KeyboardAppearanceHeightDraft.chromeHeight, accuracy: 0.001)

        // 26 键：总高 = 4×63 + 74 = 326，键盘顶在屏幕上就是 874 − 326。
        draft.adoptReportedHeight(rowHeight: 63, totalHeight: 326, sceneHeight: sceneHeight)

        XCTAssertEqual(draft.chrome, 74, accuracy: 0.001, "实测 chrome 必须替换默认的九键口径")
        XCTAssertEqual(draft.previewHeight, 4 * 63 + 74, accuracy: 0.5, "预览高度必须等于真实键盘高度")
        XCTAssertEqual(
            KeyboardHeightGuideGeometry.lineY(viewHeight: 874, previewHeight: draft.previewHeight),
            874 - 326, accuracy: 0.5, "虚线必须正好落在键盘顶边")
    }

    /// 九键键盘总高含 34pt 拼音路径条（总高 = 4×行高 + 108），chrome 不该被改小。
    @MainActor
    func testReportedNineKeyTotalHeightKeepsThePathBarChrome() {
        let sceneHeight: Double = 874
        var draft = KeyboardAppearanceHeightDraft()
        draft.adoptScene(sceneHeight: sceneHeight, defaults: nil)
        draft.adoptReportedHeight(rowHeight: 50, totalHeight: 4 * 50 + 108, sceneHeight: sceneHeight)
        XCTAssertEqual(draft.chrome, 108, accuracy: 0.001)
        XCTAssertEqual(draft.previewHeight, 4 * 50 + 108, accuracy: 0.5)
    }

    /// 拖动中外部报告不抢方向盘：草稿归手指所有，抬手后的下一次报告才会被采纳。
    @MainActor
    func testReportedHeightIsIgnoredWhileDragging() {
        let sceneHeight: Double = 874
        var draft = KeyboardAppearanceHeightDraft()
        draft.adoptScene(sceneHeight: sceneHeight, defaults: nil)
        let before = draft.previewHeight
        draft.beginDrag()
        draft.adoptReportedHeight(rowHeight: 63, totalHeight: 326, sceneHeight: sceneHeight)
        XCTAssertEqual(draft.previewHeight, before)
        XCTAssertEqual(draft.chrome, KeyboardAppearanceHeightDraft.chromeHeight, accuracy: 0.001)
    }

    /// 拖动发出的是「预览高度按实测 chrome 换回的行高」：虚线指哪、键盘就落在哪。
    @MainActor
    func testRowHeightPosterUsesMeasuredChrome() throws {
        XCTAssertEqual(
            KeyboardAppearanceHeightDraft.rowHeight(forPreview: 326, chrome: 74, sceneHeight: 874), 63)
        XCTAssertEqual(
            KeyboardAppearanceHeightDraft.rowHeight(forPreview: 4 * 45 + 74, chrome: 74, sceneHeight: 874), 45)
        // 与冻结口径（chrome 108 的井映射）在默认 chrome 下给出同一个值：老口径行为不变。
        let bounds = try XCTUnwrap(KeyboardAppearanceHeightDraft.previewBounds(sceneHeight: 844))
        let well = try XCTUnwrap(
            KeyboardAppearanceHeightDraft.wellHeight(forPreview: bounds.upperBound, sceneHeight: 844))
        XCTAssertEqual(
            KeyboardAppearanceHeightDraft.rowHeight(
                forPreview: bounds.upperBound, chrome: KeyboardAppearanceHeightDraft.chromeHeight, sceneHeight: 844),
            try KeyboardHeightSettings.rowHeight(wellHeight: Double(well), sceneHeight: 844))
    }

    /// 报告通道同时带行高与总高，两个键都要能读回来。
    @MainActor
    func testHeightReportRoundTripsRowAndTotalHeight() throws {
        let suite = "height-report-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        KeyboardHeightReport.publish(rowHeight: 63, totalHeight: 326, defaults: defaults)
        XCTAssertEqual(KeyboardHeightReport.read(defaults: defaults), 63)
        XCTAssertEqual(try XCTUnwrap(KeyboardHeightReport.readTotalHeight(defaults: defaults)), 326, accuracy: 0.001)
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
