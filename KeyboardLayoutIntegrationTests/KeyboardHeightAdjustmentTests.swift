import KeyboardPreviewUI
import UIKit
import XCTest

@testable import KeyboardCore

/// 真正的 Controller/UIKit 层级与文本代理 spy；不启动 RIME，不冒充系统扩展或真机验证。
nonisolated final class KeyboardHeightAdjustmentTests: XCTestCase {
    @MainActor
    func testHeightStorePrefersSharedAndWritesAndRemovesBoth() throws {
        let privateName = "height-private-" + UUID().uuidString
        let sharedName = "height-shared-" + UUID().uuidString
        let privateDefaults = try XCTUnwrap(UserDefaults(suiteName: privateName))
        let sharedDefaults = try XCTUnwrap(UserDefaults(suiteName: sharedName))
        defer {
            privateDefaults.removePersistentDomain(forName: privateName)
            sharedDefaults.removePersistentDomain(forName: sharedName)
        }
        let store = KeyboardHeightPreferenceStore(defaults: privateDefaults, sharedDefaults: sharedDefaults)
        privateDefaults.set(50, forKey: KeyboardHeightPreferenceStore.rowHeightKey)
        XCTAssertNil(store.read(), "App Group 键缺失是显式重置，不得复活私有行高")
        XCTAssertNil(privateDefaults.object(forKey: KeyboardHeightPreferenceStore.rowHeightKey))
        XCTAssertNotEqual(privateDefaults.object(forKey: KeyboardHeightPreferenceStore.rowHeightKey) as? Int, 45)
        sharedDefaults.set(60, forKey: KeyboardHeightPreferenceStore.rowHeightKey)
        privateDefaults.set(50, forKey: KeyboardHeightPreferenceStore.rowHeightKey)
        XCTAssertEqual(store.read(), 60, "已存在的 App Group 值仍然优先")
        XCTAssertEqual(privateDefaults.integer(forKey: KeyboardHeightPreferenceStore.rowHeightKey), 50)
        store.write(70)
        XCTAssertEqual(privateDefaults.integer(forKey: KeyboardHeightPreferenceStore.rowHeightKey), 70)
        XCTAssertEqual(sharedDefaults.integer(forKey: KeyboardHeightPreferenceStore.rowHeightKey), 70)
        store.write(nil)
        XCTAssertNil(privateDefaults.object(forKey: KeyboardHeightPreferenceStore.rowHeightKey))
        XCTAssertNil(sharedDefaults.object(forKey: KeyboardHeightPreferenceStore.rowHeightKey))
        XCTAssertNil(store.read())
    }

    /// App Group reset leaves the key absent. The next read clears the private copy and does not write 45.
    @MainActor
    func testAbsentAppGroupKeyClearsPrivateRowHeightOnNextRead() throws {
        let privateName = "height-private-reset-" + UUID().uuidString
        let sharedName = "height-shared-reset-" + UUID().uuidString
        let privateDefaults = try XCTUnwrap(UserDefaults(suiteName: privateName))
        let sharedDefaults = try XCTUnwrap(UserDefaults(suiteName: sharedName))
        defer {
            privateDefaults.removePersistentDomain(forName: privateName)
            sharedDefaults.removePersistentDomain(forName: sharedName)
        }
        let store = KeyboardHeightPreferenceStore(defaults: privateDefaults, sharedDefaults: sharedDefaults)
        store.write(70)
        sharedDefaults.removeObject(forKey: KeyboardHeightPreferenceStore.rowHeightKey)
        XCTAssertEqual(privateDefaults.object(forKey: KeyboardHeightPreferenceStore.rowHeightKey) as? Int, 70)
        XCTAssertNil(store.read())
        XCTAssertNil(privateDefaults.object(forKey: KeyboardHeightPreferenceStore.rowHeightKey))
        XCTAssertNotEqual(privateDefaults.object(forKey: KeyboardHeightPreferenceStore.rowHeightKey) as? Int, 45)
        XCTAssertNil(sharedDefaults.object(forKey: KeyboardHeightPreferenceStore.rowHeightKey))
    }

    @MainActor
    func testMarkerRequiresExactDocumentAndValidIdentity() {
        let owner = makeOwner()
        let marker = freshMarker()
        for text in [
            "ordinary", marker + "suffix", "prefix" + marker, KeyboardHeightAdjustmentMarker.prefix + "invalid",
        ] {
            owner.proxy.documentContextBeforeInput = text
            owner.textDidChange(nil)
            XCTAssertFalse(owner.isKeyboardHeightAdjusting)
        }
        owner.synchronizeKeyboardHeightAdjustment(before: marker, after: nil, documentIdentifier: nil)
        XCTAssertFalse(owner.isKeyboardHeightAdjusting)
        let split = marker.index(marker.startIndex, offsetBy: 20)
        owner.proxy.documentContextBeforeInput = String(marker[..<split])
        owner.proxy.documentContextAfterInput = String(marker[split...])
        owner.textDidChange(nil)
        XCTAssertTrue(owner.isKeyboardHeightAdjusting)
        owner.finishKeyboardHeightAdjustment(.cancelled)
    }

    @MainActor
    func testRepeatedMarkerDoesNotResetPreviewOrReenterAfterCancelOrControllerRecreation() {
        let owner = makeOwner()
        let marker = enter(owner)
        owner.previewKeyboardRowHeight(68)
        owner.textDidChange(nil)
        XCTAssertEqual(owner.keyboardHeightAdjustmentSession?.pendingRowHeight, 68)
        XCTAssertEqual(owner.keyHeight, 45)
        owner.cancelKeyboardHeightAdjustment()
        XCTAssertEqual(owner.dismissCount, 1)
        owner.textDidChange(nil)
        XCTAssertFalse(owner.isKeyboardHeightAdjusting)
        let second = makeOwner()
        second.proxy.documentContextBeforeInput = marker
        second.textDidChange(nil)
        XCTAssertFalse(second.isKeyboardHeightAdjusting)
        _ = enter(second)
        XCTAssertTrue(second.isKeyboardHeightAdjusting)
        second.finishKeyboardHeightAdjustment(.cancelled)
    }

    @MainActor
    func testConsumedUUIDSurvivesStoreRecreationWithoutPersistingSessionOrHostText() throws {
        let suite = "UI4-P3-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let token = UUID()
        XCTAssertTrue(KeyboardHeightAdjustmentTokenStore(defaults: defaults).consume(token))
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertFalse(KeyboardHeightAdjustmentTokenStore(defaults: reopened).consume(token))
        XCTAssertEqual(
            reopened.stringArray(forKey: KeyboardHeightAdjustmentTokenStore.consumedTokensKey), [token.uuidString])
        XCTAssertNil(KeyboardHeightPreferenceStore(defaults: reopened, sharedDefaults: nil).read())
    }

    @MainActor
    func testConsumedTokensKeepOnlyNewestSixtyFourAcrossStoreRecreation() throws {
        let suite = "UI4-Bounded-Tokens-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = KeyboardHeightAdjustmentTokenStore(defaults: defaults)
        let tokens = (0..<65).map { _ in UUID() }
        for token in tokens { XCTAssertTrue(store.consume(token)) }
        let expected = tokens.suffix(64).map(\.uuidString)
        XCTAssertEqual(defaults.stringArray(forKey: KeyboardHeightAdjustmentTokenStore.consumedTokensKey), expected)
        let reopened = KeyboardHeightAdjustmentTokenStore(defaults: defaults)
        for token in tokens.suffix(64) { XCTAssertFalse(reopened.consume(token)) }
        XCTAssertEqual(defaults.stringArray(forKey: KeyboardHeightAdjustmentTokenStore.consumedTokensKey)?.count, 64)
        // 被淘汰的UUID不再受去重承诺保护；再消费它应淘汰下一个最旧记录。
        XCTAssertTrue(reopened.consume(tokens[0]))
        XCTAssertEqual(
            defaults.stringArray(forKey: KeyboardHeightAdjustmentTokenStore.consumedTokensKey),
            tokens.suffix(63).map(\.uuidString) + [tokens[0].uuidString])
        XCTAssertFalse(KeyboardHeightAdjustmentTokenStore(defaults: defaults).consume(tokens[0]))
    }

    @MainActor
    func testDragIsIntegerPreviewOnlyAndClampsHandleAtBothEnds() throws {
        let owner = makeOwner(saved: 60)
        var writes: [Int?] = []
        owner.keyboardRowHeightSink = { writes.append($0) }
        _ = enter(owner)
        owner.previewKeyboardRowHeight(66.6)
        XCTAssertEqual(owner.keyboardHeightAdjustmentSession?.pendingRowHeight, 67)
        XCTAssertEqual(owner.keyHeight, 60)
        XCTAssertEqual(owner.keyboardHeightSettings.savedRowHeight, 60)
        XCTAssertTrue(writes.isEmpty)
        owner.previewKeyboardRowHeight(10_000)
        XCTAssertEqual(owner.keyboardHeightAdjustmentSession?.pendingRowHeight, 87)
        XCTAssertEqual(owner.keyHeight, 60)
        XCTAssertEqual(owner.keyboardHeightAdjustmentOverlay?.accessibilityValue, "87 点")
        owner.previewKeyboardRowHeight(-100)
        XCTAssertEqual(owner.keyboardHeightAdjustmentSession?.pendingRowHeight, 40)
        XCTAssertEqual(owner.keyHeight, 60)
        XCTAssertEqual(owner.keyboardHeightAdjustmentOverlay?.accessibilityValue, "40 点")
        owner.previewKeyboardRowHeight(.nan)
        XCTAssertEqual(owner.keyboardHeightAdjustmentSession?.pendingRowHeight, 40)
        XCTAssertEqual(owner.keyHeight, 60)
        owner.cancelKeyboardHeightAdjustment()
        XCTAssertEqual(owner.keyHeight, 60)
        XCTAssertTrue(writes.isEmpty)
        XCTAssertNil(owner.keyboardHeightAdjustmentOverlay)
        XCTAssertTrue(owner.keyboardSurfaceView.isUserInteractionEnabled)
        XCTAssertFalse(owner.keyboardSurfaceView.accessibilityElementsHidden)
    }

    @MainActor
    func testConfirmPersistsIntentValueToPrivateDefaultsAndNextAppearanceReadsIt() throws {
        let suite = "UI4-P3-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = KeyboardHeightPreferenceStore(defaults: defaults)
        store.write(70)
        let owner = makeOwner(saved: store.read())
        owner.sharedDefaults = nil
        owner.keyboardRowHeightSource = { store.read() }
        owner.keyboardRowHeightSink = { store.write($0) }
        XCTAssertFalse(owner.hasFullAccess)
        _ = enter(owner)
        owner.previewKeyboardRowHeight(67.2)
        XCTAssertEqual(store.read(), 70)
        owner.confirmKeyboardHeightAdjustment()
        XCTAssertEqual(store.read(), 67)
        XCTAssertEqual(defaults.object(forKey: KeyboardHeightPreferenceStore.rowHeightKey) as? Int, 67)
        XCTAssertFalse(owner.isKeyboardHeightAdjusting)
        XCTAssertEqual(owner.dismissCount, 1)
        owner.textDidChange(nil)
        XCTAssertFalse(owner.isKeyboardHeightAdjusting)
        let next = makeOwner(saved: store.read())
        XCTAssertEqual(next.keyHeight, 67)
    }

    @MainActor
    func testResetOnlyDeletesOnConfirmAndDragAfterResetSavesValue() throws {
        let suite = "UI4-P3-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = KeyboardHeightPreferenceStore(defaults: defaults)
        store.write(70)
        let owner = makeOwner(saved: 70)
        owner.keyboardRowHeightSink = { store.write($0) }
        _ = enter(owner)
        owner.applyKeyboardHeightReset()
        XCTAssertEqual(owner.keyboardHeightAdjustmentSession?.pendingRowHeight, KeyboardHeightSettings.defaultRowHeight)
        // 重置立即生效：真实键盘当场回到默认行高，不必等主 App 再发一次通知。
        XCTAssertEqual(owner.keyHeight, CGFloat(KeyboardHeightSettings.defaultRowHeight))
        XCTAssertEqual(store.read(), 70, "重置只在确认时删除存储")
        owner.cancelKeyboardHeightAdjustment()
        XCTAssertEqual(store.read(), 70)
        XCTAssertEqual(owner.keyHeight, 70)
        _ = enter(owner)
        owner.applyKeyboardHeightReset()
        owner.confirmKeyboardHeightAdjustment()
        XCTAssertNil(defaults.object(forKey: KeyboardHeightPreferenceStore.rowHeightKey))
        _ = enter(owner)
        owner.applyKeyboardHeightReset()
        owner.previewKeyboardRowHeight(63)
        owner.confirmKeyboardHeightAdjustment()
        XCTAssertEqual(store.read(), 63)
    }

    @MainActor
    func testPageDepartureAndHostChangeRestoreWithoutWriting() {
        for changesHost in [false, true] {
            let owner = makeOwner(saved: 60)
            var writes = 0
            owner.keyboardRowHeightSink = { _ in writes += 1 }
            let marker = enter(owner)
            owner.previewKeyboardRowHeight(70)
            if changesHost {
                owner.proxy.documentIdentifier = UUID()
            } else {
                owner.proxy.documentContextBeforeInput = ""
            }
            owner.textDidChange(nil)
            XCTAssertFalse(owner.isKeyboardHeightAdjusting)
            XCTAssertNil(owner.keyboardHeightAdjustmentOverlay)
            XCTAssertEqual(owner.keyHeight, 60)
            XCTAssertEqual(writes, 0)
            owner.proxy.documentContextBeforeInput = marker
            owner.textDidChange(nil)
            XCTAssertFalse(owner.isKeyboardHeightAdjusting)
        }
    }

    /// human-verify #5：重置只在键盘里二段确认，绝不切输入模式、不弹系统 sheet。
    @MainActor
    func testResetStaysInUniverseKeyboardWithoutPresentingOrSwitchingModes() throws {
        let owner = makeOwner(saved: 60)
        var writes = 0
        owner.keyboardRowHeightSink = { _ in writes += 1 }
        _ = enter(owner)
        owner.previewKeyboardRowHeight(70)
        owner.endKeyboardHeightDrag()
        let overlay = try XCTUnwrap(owner.keyboardHeightAdjustmentOverlay)

        fire(overlay.resetButton, on: owner)
        XCTAssertTrue(overlay.isConfirmingReset, "重置必须先进入二段确认")
        XCTAssertTrue(owner.presentedAlerts.isEmpty, "键盘扩展不得 present 控制器，否则会掉回系统键盘")
        XCTAssertEqual(owner.switchCount, 0, "重置不得切换输入模式")
        XCTAssertEqual(owner.keyboardHeightAdjustmentSession?.pendingRowHeight, 70, "确认前不得改动会话")

        fire(overlay.resetConfirmButton, on: owner)
        XCTAssertFalse(overlay.isConfirmingReset)
        XCTAssertEqual(owner.keyboardHeightAdjustmentSession?.pendingRowHeight, KeyboardHeightSettings.defaultRowHeight)
        XCTAssertEqual(owner.keyHeight, CGFloat(KeyboardHeightSettings.defaultRowHeight))
        XCTAssertEqual(owner.switchCount, 0)
        XCTAssertTrue(owner.isKeyboardHeightAdjusting, "重置后仍在同一次调节会话里")

        // 二段确认的取消只收起确认，不改会话。
        owner.previewKeyboardRowHeight(66)
        fire(overlay.resetButton, on: owner)
        fire(overlay.resetCancelButton, on: owner)
        XCTAssertFalse(overlay.isConfirmingReset)
        XCTAssertEqual(owner.keyboardHeightAdjustmentSession?.pendingRowHeight, 66)
        XCTAssertEqual(writes, 0)
        owner.finishKeyboardHeightAdjustment(.cancelled)
    }

    @MainActor
    func testWindowRemovalCancelsSessionAndRejectsCallbacksWhileHidden() {
        let owner = makeOwner(saved: 60)
        let window = attach(owner)
        defer { window.isHidden = true }
        var writes = 0
        owner.keyboardRowHeightSink = { _ in writes += 1 }
        _ = enter(owner)
        owner.previewKeyboardRowHeight(70)
        owner.view.removeFromSuperview()
        XCTAssertFalse(owner.isKeyboardHeightAdjusting)
        XCTAssertFalse(owner.keyboardHeightAdjustmentAcceptsMarkers)
        XCTAssertEqual(owner.keyHeight, 60)
        XCTAssertEqual(writes, 0)
        owner.proxy.documentContextBeforeInput = freshMarker()
        owner.textDidChange(nil)
        XCTAssertFalse(owner.isKeyboardHeightAdjusting)
    }

    @MainActor
    func testViewDisappearanceCancelsAndNextPresentationDoesNotReplayMarker() {
        let owner = makeOwner(saved: 60)
        var writes = 0
        owner.keyboardRowHeightSink = { _ in writes += 1 }
        _ = enter(owner)
        owner.previewKeyboardRowHeight(70)
        owner.viewWillDisappear(false)
        owner.viewDidDisappear(false)
        XCTAssertFalse(owner.isKeyboardHeightAdjusting)
        XCTAssertTrue(owner.keyboardHeightNeedsRead)
        XCTAssertEqual(owner.keyHeight, 60)
        XCTAssertEqual(writes, 0)
        owner.keyboardHeightAdjustmentAcceptsMarkers = true
        owner.prepareKeyboardHeightForAppearance()
        owner.textDidChange(nil)
        XCTAssertFalse(owner.isKeyboardHeightAdjusting)
    }

    @MainActor
    func testKeyDeleteCandidateAndGestureCallbacksCannotMutateHostOrComposition() throws {
        let owner = makeOwner()
        _ = enter(owner)
        // 合成宿主文本与候选；直接调用 UIKit selector/delegate，证明不依赖遮罩才阻止上屏。
        owner.proxy.documentContextBeforeInput = "synthetic-text"
        owner.proxy.calls.removeAll()
        let button = UIButton()
        button.setTitle("a", for: .normal)
        button.configuration = .plain()
        button.configuration?.title = "候选"
        button.tag = CandidateKind.continuationCandidate.rawValue
        let before = owner.controller.state.currentComposition
        owner.keyTouchDown(button)
        owner.insertKey(button)
        owner.insertDirectText(button)
        owner.insertSmartDoubleQuote(button)
        owner.insertEmoji(button)
        owner.insertCandidate(button)
        owner.insertSpace(button)
        owner.insertReturn(button)
        owner.insertT9CommonPunctuation(button)
        owner.insertKaomoji(button)
        owner.toggleInputMode(button)
        owner.toggleKeyboardPage(button)
        owner.toggleShift(button)
        owner.deleteKeyTouchDown(button, forEvent: UIEvent())
        XCTAssertNil(owner.deleteGestureSession)
        XCTAssertFalse(owner.performDeleteBackward())
        owner.performDeleteAllBeforeCursor()
        owner.restoreScrubbedGrapheme("synthetic")
        owner.commitExpandedCandidate(CandidateItem(title: "候选", kind: .continuationCandidate))
        owner.accumulatedCandidates = [CandidateItem(title: "候选", kind: .continuationCandidate)]
        owner.commitCompactCandidate(at: IndexPath(item: 0, section: 0))
        let collection = try XCTUnwrap(owner.candidateCollectionView)
        owner.collectionView(collection, didSelectItemAt: IndexPath(item: 0, section: 0))
        owner.handleKeyLongPress(UILongPressGestureRecognizer())
        owner.handleSpaceCursorLongPress(UILongPressGestureRecognizer())
        XCTAssertTrue(owner.proxy.calls.isEmpty)
        XCTAssertEqual(owner.controller.state.currentComposition, before)
        XCTAssertTrue(owner.keyPressFeedbackEmittedButtonIDs.isEmpty)
        XCTAssertFalse(owner.isCursorMovementModeActive)
        owner.finishKeyboardHeightAdjustment(.cancelled)
        // 退出后普通输入能通过同一个生产 selector；避免永久禁用输入的伪通过。
        owner.insertDirectText(button)
        XCTAssertTrue(owner.proxy.calls.contains("insert"))
    }

    @MainActor
    func testOverlayWinsHitTestingOverExpandedKeyCellsInPortraitAndLandscape() throws {
        for landscape in [false, true] {
            let owner = makeOwner(saved: 80, landscape: landscape)
            let window = attach(owner)
            defer { window.isHidden = true }
            _ = enter(owner)
            owner.previewKeyboardRowHeight(10_000)
            layout(owner, width: landscape ? 844 : 390)
            let overlay = try XCTUnwrap(owner.keyboardHeightAdjustmentOverlay)
            XCTAssertTrue(overlay.accessibilityViewIsModal)
            XCTAssertTrue(owner.keyboardSurfaceView.accessibilityElementsHidden)
            XCTAssertFalse(owner.keyboardSurfaceView.isUserInteractionEnabled)
            // human-verify #2: 行高数值行与地球键都已移除，面板上只剩三个动作。
            let visibleTexts = descendants(overlay).compactMap { ($0 as? UILabel)?.text }
            XCTAssertFalse(
                visibleTexts.contains { $0.contains("键盘行高") || $0.contains("点") },
                "不得再显示“键盘行高 xx 点”：\(visibleTexts)")
            XCTAssertNil(
                descendants(overlay).compactMap { $0 as? UIButton }.first {
                    $0.accessibilityIdentifier == "keyboardHeightNextKeyboard"
                }, "不得再有切换键盘的地球键")
            for control in [overlay.resetButton, overlay.cancelButton, overlay.confirmButton] {
                let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: owner.view)
                let hit = owner.view.hitTest(point, with: nil)
                XCTAssertTrue(hit === control || hit?.isDescendant(of: control) == true)
                XCTAssertGreaterThanOrEqual(control.bounds.height, 44)
            }
            // 系统隐藏的地球键可能位于根视图外；只验证当前可见按键的遮罩命中。
            let keys = descendants(owner.rootStack).compactMap { $0 as? KeyboardKeyButton }.filter { !$0.isHidden }
            XCTAssertFalse(keys.isEmpty)
            for key in keys {
                let point = key.convert(CGPoint(x: key.bounds.midX, y: key.bounds.midY), to: owner.view)
                let hit = owner.view.hitTest(point, with: nil)
                XCTAssertTrue(hit === overlay || hit?.isDescendant(of: overlay) == true)
            }
            owner.reloadKeyboard()
            layout(owner, width: landscape ? 844 : 390)
            XCTAssertTrue(owner.view.subviews.last === overlay)
            XCTAssertFalse(owner.keyboardSurfaceView.isUserInteractionEnabled)
            let image = UIGraphicsImageRenderer(size: owner.view.bounds.size).image { context in
                owner.view.layer.render(in: context.cgContext)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "ui4-p3-" + (landscape ? "landscape" : "portrait")
            attachment.lifetime = .keepAlways
            add(attachment)
            owner.finishKeyboardHeightAdjustment(.cancelled)
        }
    }

    @MainActor
    func testLandscapeAndHostCompressionUseEffectiveHeightWithoutImplicitWriteback() {
        let owner = makeOwner(saved: 70)
        var writes: [Int?] = []
        owner.keyboardRowHeightSink = { writes.append($0) }
        _ = enter(owner)
        owner.keyboardHeightGeometrySource = { .init(screenHeight: 390, isLandscape: true) }
        owner.synchronizeKeyboardHeightLayout()
        owner.layoutKeyboardHeightAdjustmentOverlay()
        XCTAssertEqual(owner.keyHeight, 45)
        XCTAssertEqual(owner.keyboardHeightAdjustmentMaximum(), 45)
        XCTAssertTrue(writes.isEmpty)
        owner.confirmKeyboardHeightAdjustment()
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes[0], 45)
        let compressed = makeOwner(saved: 70)
        compressed.keyboardRowHeightSink = { writes.append($0) }
        _ = enter(compressed)
        compressed.keyboardAcceptedHeight = 274
        compressed.synchronizeKeyboardHeightLayout()
        compressed.previewKeyboardRowHeight(70)
        XCTAssertEqual(compressed.keyHeight, 50)
        compressed.confirmKeyboardHeightAdjustment()
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes[1], 70)
    }

    @MainActor
    func testSubminimumHostBudgetClampsVisibleAndAllowsResolveOnConfirm() {
        let owner = makeOwner(saved: 70)
        var writes = 0
        owner.keyboardRowHeightSink = { _ in writes += 1 }
        _ = enter(owner)
        owner.keyboardAcceptedHeight = 216
        owner.synchronizeKeyboardHeightLayout()
        XCTAssertEqual(owner.keyboardHeightStatus, "hostBudgetClampedToMinimum")
        XCTAssertEqual(owner.view.alpha, 1)
        XCTAssertTrue(owner.keyboardHeightConstraint?.isActive ?? false)
        XCTAssertEqual(owner.keyHeight, CGFloat(KeyboardHeightSettings.minimumRowHeight))
        owner.confirmKeyboardHeightAdjustment()
        // Confirm re-resolves successfully under fail-open; session saves its preview intent.
        XCTAssertFalse(owner.isKeyboardHeightAdjusting)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(owner.keyboardHeightSettings.savedRowHeight, 70)
    }

    @MainActor
    func testVoiceOverEscapeCancelsAndOverlayHasAdjustableSemantics() throws {
        let owner = makeOwner(saved: 60)
        _ = enter(owner)
        let overlay = try XCTUnwrap(owner.keyboardHeightAdjustmentOverlay)
        XCTAssertEqual(overlay.accessibilityLabel, "键盘行高")
        XCTAssertTrue(overlay.accessibilityTraits.contains(.adjustable))
        XCTAssertEqual(overlay.accessibilityValue, "60 点")
        owner.previewKeyboardRowHeight(70)
        XCTAssertTrue(overlay.accessibilityPerformEscape())
        XCTAssertFalse(owner.isKeyboardHeightAdjusting)
        XCTAssertEqual(owner.keyHeight, 60)
    }

    @MainActor
    func testWindowDragKeepsGeometryUntilOneEndAndCancelRestoresAppliedPreview() throws {
        let owner = makeOwner(saved: 60)
        let window = attach(owner)
        defer { window.isHidden = true }
        var writes = 0
        owner.keyboardRowHeightSink = { _ in writes += 1 }
        _ = enter(owner)
        layout(owner)
        let overlay = try XCTUnwrap(owner.keyboardHeightAdjustmentOverlay)
        // r4 微信同款：进入保持当前真实高度，不做 maxSurface 预撑高。
        let request = owner.keyboardHeightConstraint?.constant
        XCTAssertEqual(request, owner.preferredKeyboardHeight)
        let rows = owner.keyboardHeightConstraints.compactMap { $0.constraint?.constant }
        for value: Double in [65, 70, 75] {
            owner.previewKeyboardRowHeight(value)
            owner.viewDidLayoutSubviews()
            overlay.layoutIfNeeded()
            XCTAssertEqual(owner.keyHeight, 60)
            XCTAssertEqual(owner.keyboardHeightConstraint?.constant, request)
            XCTAssertEqual(owner.keyboardHeightConstraints.compactMap { $0.constraint?.constant }, rows)
            XCTAssertEqual(overlay.accessibilityValue, "\(Int(value)) 点")
            XCTAssertEqual(writes, 0)
        }
        owner.endKeyboardHeightDrag()
        layout(owner)
        XCTAssertEqual(owner.keyHeight, 75)
        XCTAssertNotEqual(owner.keyboardHeightConstraint?.constant, request, "松手后按新行高刷新真实高度")
        let appliedRequest = owner.keyboardHeightConstraint?.constant
        owner.endKeyboardHeightDrag()
        XCTAssertEqual(owner.keyHeight, 75)
        XCTAssertEqual(owner.keyboardHeightConstraint?.constant, appliedRequest)
        XCTAssertNil(owner.keyboardHeightAdjustmentSession?.dragMaximum)
        owner.previewKeyboardRowHeight(80)
        owner.cancelKeyboardHeightDrag()
        XCTAssertEqual(owner.keyHeight, 75)
        XCTAssertEqual(overlay.accessibilityValue, "75 点")
        owner.endKeyboardHeightDrag()
        XCTAssertEqual(owner.keyHeight, 75)
        XCTAssertEqual(writes, 0)
        owner.cancelKeyboardHeightAdjustment()
        XCTAssertEqual(owner.keyHeight, 60)
    }

    @MainActor
    func testAccessibilityAppliesFivePointStepsWithoutTouchEnd() throws {
        let owner = makeOwner(saved: 60)
        _ = enter(owner)
        let overlay = try XCTUnwrap(owner.keyboardHeightAdjustmentOverlay)
        overlay.accessibilityIncrement()
        XCTAssertEqual(owner.keyHeight, 65)
        XCTAssertEqual(overlay.accessibilityValue, "65 点")
        overlay.accessibilityDecrement()
        XCTAssertEqual(owner.keyHeight, 60)
        XCTAssertEqual(overlay.accessibilityValue, "60 点")
        owner.endKeyboardHeightDrag()
        XCTAssertEqual(owner.keyHeight, 60)
        owner.finishKeyboardHeightAdjustment(.cancelled)
    }

    @MainActor
    func testSavedSixtyRestoresAfterRotationHostRespondsToNewHeight() throws {
        let owner = makeOwner(saved: 60)
        var saved: Int? = 60
        var writes = 0
        owner.keyboardRowHeightSource = { saved }
        owner.keyboardRowHeightSink = {
            saved = $0; writes += 1
        }
        _ = enter(owner)
        owner.previewKeyboardRowHeight(60)
        owner.endKeyboardHeightDrag()
        owner.confirmKeyboardHeightAdjustment()
        XCTAssertEqual(saved, 60)
        XCTAssertEqual(writes, 1)
        let window = attach(owner)
        defer { window.isHidden = true }
        owner.hostLifecycleRecoveryGate.noteViewWillAppear(context: nil)
        owner.hostLifecycleRecoveryGate.noteViewDidAppear(hasWindow: true)
        XCTAssertEqual(owner.hostLifecycleRecoveryGate.phase, .visible)
        XCTAssertNotNil(owner.view.window)

        owner.view.bounds.size = CGSize(width: 390, height: 314)
        owner.synchronizeKeyboardHeightLayout()
        XCTAssertEqual(owner.keyHeight, 60)
        owner.keyboardHeightGeometrySource = { .init(screenHeight: 390, isLandscape: true) }
        owner.view.bounds.size = CGSize(width: 844, height: 254)
        owner.synchronizeKeyboardHeightLayout()
        owner.synchronizeKeyboardHeightLayout()
        XCTAssertEqual(owner.keyHeight, 45)
        XCTAssertEqual(saved, 60)
        XCTAssertEqual(owner.keyboardHeightSettings.savedRowHeight, 60)

        // 方向先回竖屏，宿主仍给旧的横屏高度；重复布局覆盖预算重采样。
        owner.keyboardHeightGeometrySource = { .init(screenHeight: 844, isLandscape: false) }
        owner.view.bounds.size = CGSize(width: 390, height: 254)
        owner.synchronizeKeyboardHeightLayout()
        owner.synchronizeKeyboardHeightLayout()
        print(
            "ORIENTATION_REPRO oldHost keyHeight=\(owner.keyHeight) accepted=\(String(describing: owner.keyboardAcceptedHeight))"
        )
        XCTAssertEqual(saved, 60)
        XCTAssertEqual(owner.keyboardHeightSettings.savedRowHeight, 60)
        XCTAssertEqual(owner.keyboardHeightConstraint?.constant, 314)

        // 随后宿主真正响应314pt，不用永久矮预算伪造“永久卡住”。
        owner.view.bounds.size = CGSize(width: 390, height: 314)
        owner.synchronizeKeyboardHeightLayout()
        owner.synchronizeKeyboardHeightLayout()
        print(
            "ORIENTATION_REPRO sufficientHost keyHeight=\(owner.keyHeight) accepted=\(String(describing: owner.keyboardAcceptedHeight))"
        )
        XCTAssertEqual(owner.keyHeight, 60)
        XCTAssertEqual(owner.preferredKeyboardHeight, 314)
        XCTAssertNil(owner.keyboardAcceptedHeight)
        XCTAssertEqual(saved, 60)
        XCTAssertEqual(owner.keyboardHeightSettings.savedRowHeight, 60)
        XCTAssertEqual(writes, 1)
    }

    /// App Group 写值 + Darwin 通知真的能驱动键盘里的实时预览，而不只是源码里存在回调。
    @MainActor
    func testDarwinHeightNotificationStagesLivePreviewOnKeyboard() async throws {
        let suite = "height-notify-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = makeOwner(defaults: defaults)
        owner.keyboardRowHeightSink = { _ in }
        _ = enter(owner)

        defaults.set(60, forKey: KeyboardPreviewNotification.heightKey)
        let received = expectation(description: "darwin height notification")
        let observer = KeyboardPreviewSignalObserver { [weak owner] in
            owner?.refreshSettingsPreview()
            received.fulfill()
        }
        KeyboardPreviewNotification.post()
        await fulfillment(of: [received], timeout: 3)

        XCTAssertEqual(owner.keyboardHeightAdjustmentSession?.pendingRowHeight, 60)
        XCTAssertEqual(owner.keyboardHeightAdjustmentOverlay?.accessibilityValue, "60 点")
        withExtendedLifetime(observer) {}
    }

    /// 键盘遮罩上的确认 / 取消直接结束会话，确认把目标值交给保存回调。
    @MainActor
    func testOverlayConfirmAndCancelButtonsDriveTheSession() {
        let confirmed = makeOwner()
        var saved: Int?
        confirmed.keyboardRowHeightSink = { saved = $0 }
        _ = enter(confirmed)
        confirmed.previewKeyboardRowHeight(70)
        confirmed.endKeyboardHeightDrag()
        try? XCTUnwrap(confirmed.keyboardHeightAdjustmentOverlay?.confirmButton).map { fire($0, on: confirmed) }
        XCTAssertEqual(saved, 70)
        XCTAssertEqual(confirmed.dismissCount, 1)
        XCTAssertFalse(confirmed.isKeyboardHeightAdjusting)
        XCTAssertNil(confirmed.keyboardHeightAdjustmentOverlay)

        let cancelled = makeOwner()
        cancelled.keyboardRowHeightSink = { _ in XCTFail("取消不得写保存回调") }
        _ = enter(cancelled)
        cancelled.previewKeyboardRowHeight(70)
        try? XCTUnwrap(cancelled.keyboardHeightAdjustmentOverlay?.cancelButton).map { fire($0, on: cancelled) }
        XCTAssertEqual(cancelled.dismissCount, 1)
        XCTAssertFalse(cancelled.isKeyboardHeightAdjusting)
        XCTAssertEqual(cancelled.keyHeight, 45, "取消应恢复原行高")
    }

    /// 取消 / 确认都要把终态发给主 App：页面据此收起键盘并返回上一页（human-verify #6）。
    @MainActor
    func testCancelAndConfirmPublishPageDismissingExitRecord() throws {
        let suite = "height-exit-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let cancelled = makeOwner(defaults: defaults)
        cancelled.keyboardRowHeightSink = { _ in }
        _ = enter(cancelled)
        cancelled.previewKeyboardRowHeight(70)
        XCTAssertNil(KeyboardPreviewHeightExit.read(defaults: defaults), "会话开始前没有任何终态记录")
        cancelled.cancelKeyboardHeightAdjustment()
        let afterCancel = try XCTUnwrap(KeyboardPreviewHeightExit.read(defaults: defaults))
        XCTAssertEqual(afterCancel.reason, "cancelled")
        XCTAssertTrue(afterCancel.dismissesPage)

        let confirmed = makeOwner(defaults: defaults)
        var saved: Int?
        confirmed.keyboardRowHeightSink = { saved = $0 }
        _ = enter(confirmed)
        confirmed.previewKeyboardRowHeight(66)
        confirmed.endKeyboardHeightDrag()
        confirmed.confirmKeyboardHeightAdjustment()
        let afterConfirm = try XCTUnwrap(KeyboardPreviewHeightExit.read(defaults: defaults))
        XCTAssertEqual(afterConfirm.reason, "confirmed")
        XCTAssertTrue(afterConfirm.dismissesPage)
        XCTAssertNotEqual(afterConfirm.token, afterCancel.token)
        XCTAssertEqual(saved, 66)

        // 被动收尾（页面离开 / 键盘销毁）不是用户请求，不能把主 App 弹回去。
        let passive = makeOwner(defaults: defaults)
        _ = enter(passive)
        passive.finishKeyboardHeightAdjustment(.disappeared)
        let afterPassive = try XCTUnwrap(KeyboardPreviewHeightExit.read(defaults: defaults))
        XCTAssertEqual(afterPassive.reason, "disappeared")
        XCTAssertFalse(afterPassive.dismissesPage)
    }

    /// 样式预览页给出样例候选、禁用按键输入，并随通知在 26 键与九键之间真实切换。
    @MainActor
    func testStylePreviewShowsSampleCandidatesAndSwitchesLayoutFromNotification() throws {
        let suite = "style-notify-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = makeOwner(defaults: defaults)
        owner.isStylePreview = true
        defaults.set(KeyboardLayoutStyle.twentySixKey.rawValue, forKey: KeyboardPreviewNotification.layoutKey)
        owner.refreshSettingsPreview()

        // human-verify #3：26 键预览的候选栏只放候选，「ni hao」属于输入框里的合成文本。
        XCTAssertEqual(owner.presentedCandidates.map(\.title), ["你", "好", "你好"])
        XCTAssertFalse(
            owner.presentedCandidates.contains { $0.kind == .composition }, "样式预览不得把合成文本塞进候选栏")
        XCTAssertFalse(owner.shouldReserveT9PinyinPathBar, "26 键预览不得占用拼音栏那 34pt")
        XCTAssertEqual(owner.presentedT9PinyinPathBarHeight, 0)
        XCTAssertFalse(owner.rootStack.isUserInteractionEnabled, "样式预览不得接受按键输入")
        XCTAssertTrue(owner.letterButtons.contains { $0.title(for: .normal) == "q" })

        defaults.set(KeyboardLayoutStyle.nineKey.rawValue, forKey: KeyboardPreviewNotification.layoutKey)
        owner.refreshSettingsPreview()
        XCTAssertFalse(owner.letterButtons.contains { $0.title(for: .normal) == "q" }, "九键预览不应含 26 键字母")
        XCTAssertTrue(descendants(owner.rootStack).contains { $0 is T9NineKeyChromeHost })
        XCTAssertFalse(owner.rootStack.isUserInteractionEnabled)

        // human-verify #3：九键预览必须有专用拼音栏，示例音节 ni / hao 放在拼音栏里。
        XCTAssertTrue(owner.shouldReserveT9PinyinPathBar)
        XCTAssertEqual(owner.presentedT9PinyinPathBarHeight, 34, "九键预览要留出拼音栏那一行")
        XCTAssertEqual(owner.stylePreviewT9Paths.map(\.displayText), ["ni", "hao"])
        owner.view.layoutIfNeeded()
        let pathBar = try XCTUnwrap(owner.t9PinyinPathBarView)
        XCTAssertEqual(pathBar.frame.height, 34, accuracy: 0.5)
        XCTAssertFalse(pathBar.isHidden)

        // 同一路径上的字体设置刷新：键帽样式必须从 App Group 重新读取。
        defaults.set(20, forKey: CharacterKeyStyle.sizeKey)
        owner.refreshSettingsPreview()
        XCTAssertEqual(owner.characterKeyStyle.size, 20)
    }

    /// human-verify #8：字符键字号必须在**同一批按钮实例**上原地变大变小，不重建视图树。
    @MainActor
    func testKeycapFontSizeScalesExistingButtonsInPlaceWithoutRebuildingRows() throws {
        let suite = "style-keysize-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = makeOwner(defaults: defaults)
        owner.isStylePreview = true
        defaults.set(KeyboardLayoutStyle.twentySixKey.rawValue, forKey: KeyboardPreviewNotification.layoutKey)
        defaults.set(13, forKey: CharacterKeyStyle.sizeKey)
        owner.refreshSettingsPreview()

        let keyButtons = descendants(owner.rootStack).compactMap { $0 as? KeyboardKeyButton }
        let rowViews = owner.rootStack.arrangedSubviews.map(ObjectIdentifier.init)
        let printSize = try XCTUnwrap(keyButtons.first?.titleLabel?.font.pointSize)
        XCTAssertEqual(printSize, 13, accuracy: 0.5)
        XCTAssertFalse(keyButtons.isEmpty)

        defaults.set(22, forKey: CharacterKeyStyle.sizeKey)
        owner.refreshSettingsPreview()

        let after = descendants(owner.rootStack).compactMap { $0 as? KeyboardKeyButton }
        XCTAssertEqual(after.map(ObjectIdentifier.init), keyButtons.map(ObjectIdentifier.init), "键帽实例必须原样保留")
        XCTAssertEqual(owner.rootStack.arrangedSubviews.map(ObjectIdentifier.init), rowViews, "行不得重建")
        let grown = try XCTUnwrap(after.first?.titleLabel?.font.pointSize)
        XCTAssertEqual(grown, 22, accuracy: 0.5, "字号必须就地变大")
        XCTAssertEqual(owner.characterKeyStyle.size, 22)
    }

    /// human-verify #7：候选字号变化只重配候选栏，键帽字体一概不动。
    @MainActor
    func testCandidateFontSizeOnlyRefreshesCandidateBarNotKeycaps() throws {
        let suite = "style-tier-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = makeOwner(defaults: defaults)
        owner.isStylePreview = true
        defaults.set(KeyboardLayoutStyle.twentySixKey.rawValue, forKey: KeyboardPreviewNotification.layoutKey)
        defaults.set(17, forKey: CharacterKeyStyle.sizeKey)
        owner.refreshSettingsPreview()
        let before = descendants(owner.rootStack).compactMap { $0 as? KeyboardKeyButton }
        let fontsBefore = before.map { $0.titleLabel?.font.pointSize }
        let identitiesBefore = before.map(ObjectIdentifier.init)

        defaults.set(22, forKey: CandidateFontSettings.storageKey)
        owner.refreshSettingsPreview()

        let after = descendants(owner.rootStack).compactMap { $0 as? KeyboardKeyButton }
        XCTAssertEqual(after.map(ObjectIdentifier.init), identitiesBefore, "候选字号不得重建键帽")
        XCTAssertEqual(after.map { $0.titleLabel?.font.pointSize }, fontsBefore, "候选字号不得改键帽字体")
        XCTAssertEqual(owner.candidateFontSnapshot.settings.tier, 22, "候选栏快照必须重新读取")
    }

    @MainActor
    func testCompressedPreviewKeepsProductMaximumAndSavesHigherAndLowerIntent() {
        for intent in [70, 40] {
            let owner = makeOwner(saved: 60)
            var saved: Int?
            owner.keyboardRowHeightSink = { saved = $0 }
            _ = enter(owner)
            owner.keyboardAcceptedHeight = 254
            owner.synchronizeKeyboardHeightLayout()
            XCTAssertEqual(owner.keyHeight, 45)
            XCTAssertEqual(owner.keyboardHeightAdjustmentMaximum(), 87)
            owner.previewKeyboardRowHeight(Double(intent))
            owner.endKeyboardHeightDrag()
            let window = attach(owner)
            defer { window.isHidden = true }
            owner.hostLifecycleRecoveryGate.noteViewWillAppear(context: nil)
            owner.hostLifecycleRecoveryGate.noteViewDidAppear(hasWindow: true)
            owner.view.bounds.size.height = 254
            owner.synchronizeKeyboardHeightLayout(isHostLayout: true)
            owner.synchronizeKeyboardHeightLayout(isHostLayout: true)
            owner.heightBudgetFrames.settle()
            XCTAssertEqual(owner.keyHeight, CGFloat(min(intent, 45)))
            owner.confirmKeyboardHeightAdjustment()
            XCTAssertEqual(saved, intent)
            let reopened = makeOwner(saved: saved)
            XCTAssertEqual(reopened.keyHeight, CGFloat(intent))
        }
    }

    /// `UIControl.sendActions(for:)` 在测试进程里不回调 target（allTargets 正确、
    /// isEnabled 为真仍无效果），因此这里读出生产代码实际绑定的 selector 并调用它：
    /// 既验证绑定关系，又走同一条动作路径。
    @MainActor
    private func fire(_ button: UIButton, on owner: UIViewController) {
        let selectors = button.actions(forTarget: owner, forControlEvent: .touchUpInside) ?? []
        XCTAssertFalse(selectors.isEmpty, "\(button.accessibilityIdentifier ?? "?") 未绑定 action")
        for name in selectors {
            XCTAssertTrue(owner.responds(to: NSSelectorFromString(name)), "\(name) 未实现")
            owner.perform(NSSelectorFromString(name))
        }
    }

    @MainActor
    private func makeOwner(
        saved: Int? = nil, landscape: Bool = false, defaults: UserDefaults? = nil
    ) -> HeightAdjustmentTestController {
        let owner = HeightAdjustmentTestController()
        if let defaults { owner.sharedDefaults = defaults }
        owner.heightBudgetFrames.attach(to: owner)
        owner.loadViewIfNeeded()
        owner.controller = KeyboardController(state: KeyboardState(inputMode: .english))
        owner.keyboardHeightAdjustmentTokenConsumer = { HeightAdjustmentTestTokens.consumed.insert($0).inserted }
        owner.keyboardRowHeightSource = { saved }
        owner.keyboardRowHeightSink = { _ in XCTFail("Unexpected preference write") }
        owner.keyboardHeightGeometrySource = { .init(screenHeight: landscape ? 390 : 844, isLandscape: landscape) }
        owner.prepareKeyboardHeightForAppearance()
        owner.installKeyboardUIIfNeeded()
        owner.keyboardHeightAdjustmentAcceptsMarkers = true
        layout(owner, width: landscape ? 844 : 390)
        return owner
    }

    @MainActor
    private func enter(_ owner: HeightAdjustmentTestController) -> String {
        let marker = freshMarker()
        owner.proxy.documentContextBeforeInput = marker
        owner.proxy.documentContextAfterInput = ""
        owner.textDidChange(nil)
        XCTAssertTrue(owner.isKeyboardHeightAdjusting)
        return marker
    }

    @MainActor
    private func freshMarker() -> String {
        KeyboardHeightAdjustmentMarker.prefix + UUID().uuidString
    }

    @MainActor
    private func layout(_ owner: KeyboardViewController, width: CGFloat = 390) {
        owner.view.frame = CGRect(x: 0, y: 0, width: width, height: owner.preferredKeyboardHeight)
        owner.view.setNeedsLayout()
        owner.view.layoutIfNeeded()
        owner.rootStack.layoutIfNeeded()
        owner.keyboardHeightAdjustmentOverlay?.layoutIfNeeded()
    }

    @MainActor
    private func attach(_ owner: KeyboardViewController) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: owner.view.bounds.width, height: 500))
        let host = UIViewController()
        window.rootViewController = host
        host.view.addSubview(owner.view)
        window.isHidden = false
        return window
    }

    @MainActor
    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }
}

@MainActor
private final class HeightAdjustmentTestController: KeyboardViewController {
    let heightBudgetFrames = HeightBudgetTestFrames()
    let proxy = HeightAdjustmentTextProxy()
    var dismissCount = 0
    var switchCount = 0
    var wasAdjustingWhenSwitched = false
    var presentedAlerts: [UIAlertController] = []
    override var textDocumentProxy: UITextDocumentProxy { proxy }
    override var hasFullAccess: Bool { false }
    override func viewDidLoad() { /* 只跳过引擎 bootstrap，仍使用生产 loadView 与动作。 */  }
    override func present(
        _ viewControllerToPresent: UIViewController, animated flag: Bool, completion: (() -> Void)?
    ) {
        // 测试宿主没有真实 presentation 环境；只记录被弹出的 alert 供断言。
        if let alert = viewControllerToPresent as? UIAlertController { presentedAlerts.append(alert) }
        completion?()
    }
    override func dismissKeyboard() { dismissCount += 1 }
    override func advanceToNextInputMode() {
        wasAdjustingWhenSwitched = isKeyboardHeightAdjusting
        switchCount += 1
    }
}

@MainActor
private final class HeightAdjustmentTextProxy: NSObject, UITextDocumentProxy {
    var documentContextBeforeInput: String?
    var documentContextAfterInput: String?
    var selectedText: String?
    var documentInputMode: UITextInputMode?
    var documentIdentifier = UUID()
    var keyboardType: UIKeyboardType = .asciiCapable
    var keyboardAppearance: UIKeyboardAppearance = .default
    var returnKeyType: UIReturnKeyType = .default
    var hasText: Bool { !(documentContextBeforeInput ?? "").isEmpty }
    var calls: [String] = []
    func insertText(_ text: String) { calls.append("insert") }
    func deleteBackward() { calls.append("delete") }
    func adjustTextPosition(byCharacterOffset offset: Int) { calls.append("cursor") }
    func setMarkedText(_ markedText: String, selectedRange: NSRange) { calls.append("marked") }
    func unmarkText() { calls.append("unmark") }
}

nonisolated extension KeyboardHeightAdjustmentTests {
    /// PB-106: the overlay must deliver the drag through direct touches.
    /// `UIPanGestureRecognizer` has a system slop and swallows `.began`
    /// translation, so the line does not move on the first points of travel.
    @MainActor
    func testOverlayProvidesZeroThresholdDirectTouchDragSeam() {
        let overlay = KeyboardHeightAdjustmentOverlay()
        // Direct-touch seams are called directly (they are Swift methods, not
        // Objective-C selectors, so `responds(to:)` cannot see them).
        overlay.configureCurrentHeightDrag(overlayHeight: 300, pendingRowHeight: 60, maximumRowHeight: 100)
        overlay.applyDragBegan(atY: 0)
        XCTAssertTrue(overlay.isDragging)
        overlay.applyDragMoved(toY: 1)
        XCTAssertEqual(overlay.lineY, 1, accuracy: 0.001)
        overlay.applyDragEnded(atY: 1)
        XCTAssertFalse(overlay.isDragging)
        let panRecognizers = (overlay.gestureRecognizers ?? []).filter { $0 is UIPanGestureRecognizer }
        XCTAssertTrue(
            panRecognizers.isEmpty,
            "a UIPanGestureRecognizer is the mechanism that produces the deadzone")
    }

    @MainActor
    func testOnePointOfTravelMovesLineOnePointInBothDirections() {
        let overlay = KeyboardHeightAdjustmentOverlay()
        overlay.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
        overlay.configureCurrentHeightDrag(overlayHeight: 300, pendingRowHeight: 60, maximumRowHeight: 100)

        overlay.applyDragBegan(atY: 0)
        overlay.applyDragMoved(toY: 1)
        XCTAssertEqual(overlay.lineY, 1, accuracy: 0.001, "下拖 1pt 立即生效")
        overlay.applyDragMoved(toY: -1)
        XCTAssertEqual(overlay.lineY, 0, accuracy: 0.001, "上拖视觉裁在顶边，不画出扩展")
        overlay.applyDragEnded(atY: -1)
        XCTAssertFalse(overlay.isDragging)
    }

    @MainActor
    func testHandleAndKeyboardTopEdgeBothStartDrag() {
        let overlay = KeyboardHeightAdjustmentOverlay()
        overlay.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
        overlay.configureGuide(lineY: 150, minLineY: 20, maxLineY: 280)

        let handlePoint = overlay.handleView.center
        XCTAssertTrue(overlay.acceptsDragTouch(at: handlePoint), "handle must start a drag")
        let topEdge = CGPoint(x: 195, y: 2)
        XCTAssertTrue(overlay.acceptsDragTouch(at: topEdge), "keyboard top edge must start a drag")
    }

    @MainActor
    func testGlassPanelButtonsAreNotDragStarts() throws {
        let overlay = KeyboardHeightAdjustmentOverlay()
        overlay.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
        overlay.layoutIfNeeded()
        let glass = try XCTUnwrap(
            overlay.subviews.compactMap { $0 as? UIVisualEffectView }.first)
        let insideGlass = CGPoint(x: glass.frame.midX, y: glass.frame.midY)
        XCTAssertFalse(
            overlay.acceptsDragTouch(at: insideGlass),
            "touches on the action panel belong to its buttons, not to the drag")
    }

    @MainActor
    func testSecondDragDoesNotJump() {
        let overlay = KeyboardHeightAdjustmentOverlay()
        overlay.configureCurrentHeightDrag(overlayHeight: 300, pendingRowHeight: 60, maximumRowHeight: 100)
        overlay.applyDragBegan(atY: 0)
        overlay.applyDragMoved(toY: 30)
        overlay.applyDragEnded(atY: 30)
        XCTAssertEqual(overlay.lineY, 0, accuracy: 0.001, "松手后虚线归位到当前键盘顶")

        overlay.applyDragBegan(atY: 0)
        XCTAssertEqual(overlay.lineY, 0, accuracy: 0.001)
        overlay.applyDragMoved(toY: 1)
        XCTAssertEqual(overlay.lineY, 1, accuracy: 0.001)
    }

    @MainActor
    func testDragBeganLeavesOuterFrameUntouched() {
        let overlay = KeyboardHeightAdjustmentOverlay()
        overlay.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
        let before = overlay.frame

        overlay.applyDragBegan(atY: 100)

        XCTAssertEqual(overlay.frame, before, "drag began must not resize the outer surface")
    }

    @MainActor
    func testLandscapeClampKeepsLineInsideBounds() {
        let overlay = KeyboardHeightAdjustmentOverlay()
        overlay.configureCurrentHeightDrag(overlayHeight: 300, pendingRowHeight: 50, maximumRowHeight: 100)
        let floor = 4 * CGFloat(50 - KeyboardHeightSettings.minimumRowHeight)
        overlay.applyDragBegan(atY: 0)
        overlay.applyDragMoved(toY: -500)
        XCTAssertEqual(overlay.lineY, 0, accuracy: 0.001)
        overlay.applyDragMoved(toY: 5000)
        XCTAssertEqual(overlay.lineY, floor, accuracy: 0.001)
    }

    @MainActor
    func testVoiceOverAdjustableActionsAreUnchanged() {
        let overlay = KeyboardHeightAdjustmentOverlay()
        var events: [Bool] = []
        overlay.onAccessibilityAdjustment = { events.append($0) }

        overlay.accessibilityIncrement()
        overlay.accessibilityDecrement()

        XCTAssertEqual(events, [true, false])
    }

    @MainActor
    func testGuideLayerHasNoImplicitPathAnimation() {
        let overlay = KeyboardHeightAdjustmentOverlay()
        XCTAssertTrue(overlay.guideLineLayer.actions?["path"] is NSNull)
        overlay.configureGuide(lineY: 100, minLineY: 0, maxLineY: 300)
        XCTAssertNil(overlay.guideLineLayer.animation(forKey: "path"))
    }
}

nonisolated extension KeyboardHeightAdjustmentTests {
    /// r4：下拖有下限、上拖不受限（视觉裁顶，行高按位移增长）。
    @MainActor
    func testDownwardDragClampsAtMinimumRowHeight() throws {
        let owner = makeOwner(saved: 60)
        let window = attach(owner)
        defer { window.isHidden = true }
        _ = enter(owner)
        layout(owner)
        let overlay = try XCTUnwrap(owner.keyboardHeightAdjustmentOverlay)

        overlay.applyDragBegan(atY: 0)
        overlay.applyDragMoved(toY: 1000)
        XCTAssertEqual(overlay.lineY, overlay.maxLineY, accuracy: 0.001)
        overlay.applyDragEnded(atY: 1000)
        XCTAssertEqual(
            owner.keyboardHeightAdjustmentSession?.pendingRowHeight,
            KeyboardHeightSettings.minimumRowHeight,
            "下拖到底正好停在最小行高")
    }
}

nonisolated extension KeyboardHeightAdjustmentTests {
    /// r4 微信同款：进入保持当前真实高度，不做 maxSurface 预撑高。
    @MainActor
    func testEntryKeepsCurrentHeightWithoutPreExpansion() throws {
        let owner = makeOwner(saved: 60)
        let window = attach(owner)
        defer { window.isHidden = true }
        _ = enter(owner)
        layout(owner)

        XCTAssertEqual(owner.keyboardHeightConstraint?.constant, owner.preferredKeyboardHeight)
        XCTAssertNotEqual(
            owner.keyboardHeightConstraint?.priority, .required,
            "会话不得用 required 覆盖高度请求，否则会出现系统灰底空壳")
    }

    /// r4：手指越过键盘顶边后 touchesMoved 仍回传负 y，视觉裁在 y=0，
    /// 但目标行高按真实位移连续增长。
    @MainActor
    func testUpwardDragBeyondTopEdgeTracksNegativeDelta() throws {
        let owner = makeOwner(saved: 60)
        let window = attach(owner)
        defer { window.isHidden = true }
        _ = enter(owner)
        layout(owner)
        let overlay = try XCTUnwrap(owner.keyboardHeightAdjustmentOverlay)
        let initial = try XCTUnwrap(owner.keyboardHeightAdjustmentSession?.pendingRowHeight)

        overlay.applyDragBegan(atY: 20)
        overlay.applyDragMoved(toY: -8)
        XCTAssertEqual(overlay.lineY, 0, accuracy: 0.001, "视觉上不能画出扩展顶边")
        overlay.applyDragEnded(atY: -8)

        let expected = initial + 7  // 28pt 位移 ÷ 4 行
        let after = try XCTUnwrap(owner.keyboardHeightAdjustmentSession?.pendingRowHeight)
        XCTAssertEqual(after, expected, "行高必须按负位移连续增长，而不是被钳在边界")
    }
}

@MainActor
private enum HeightAdjustmentTestTokens {
    static var consumed: Set<UUID> = []
}
