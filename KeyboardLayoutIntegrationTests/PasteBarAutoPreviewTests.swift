import KeyboardCore
import KeyboardPreviewUI
import UIKit
import XCTest
import os

@testable import KeyboardCore

nonisolated final class PasteBarAutoPreviewTests: XCTestCase {
    @MainActor
    func testAutoPreviewLoadsWithoutExplicitTapAndIsIdempotentForSameChangeCount() async throws {
        let reader = AutoPreviewTestReader(changeCount: 20, text: "自动预览")
        let sut = await makeOwner(reader: reader)

        sut.pasteSession.noteAppearance()
        sut.refreshPasteToolbar()
        try await waitUntil { sut.pastePreviewView != nil && reader.readCalls >= 1 }

        XCTAssertEqual(reader.readCalls, 1)
        XCTAssertEqual(
            sut.pasteSession.preview,
            .ready(.text(full: "自动预览", summary: "自动预览", isLink: false))
        )

        // Same changeCount on repeated refresh and next appearance must reuse without re-reading.
        sut.refreshPasteToolbar()
        sut.pasteSession.noteAppearance()
        sut.refreshPasteToolbar()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(reader.readCalls, 1)
        XCTAssertEqual(
            sut.pasteSession.preview,
            .ready(.text(full: "自动预览", summary: "自动预览", isLink: false))
        )
    }

    @MainActor
    func testCloseSuppressesOnlyCurrentChangeCountAndRearmsOnNewChangeCount() async throws {
        let reader = AutoPreviewTestReader(changeCount: 10, text: "第一条")
        let sut = await makeOwner(reader: reader)

        sut.pasteSession.noteAppearance()
        sut.refreshPasteToolbar()
        try await waitUntil { sut.pastePreviewView != nil }
        XCTAssertEqual(reader.readCalls, 1)

        sut.pasteSession.closePreview()
        sut.refreshPasteToolbar()
        XCTAssertNil(sut.pastePreviewView)

        // Re-opening with the same changeCount stays suppressed and does not re-read.
        sut.pasteSession.noteAppearance()
        sut.refreshPasteToolbar()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(sut.pasteSession.preview, .suppressed)
        XCTAssertNil(sut.pastePreviewView)
        XCTAssertEqual(reader.readCalls, 1)

        // New copy bumps changeCount -> re-arms and shows new preview.
        reader.update(changeCount: 11, text: "第二条")
        sut.pasteSession.noteAppearance()
        sut.refreshPasteToolbar()
        try await waitUntil { sut.pastePreviewView != nil && reader.readCalls >= 2 }
        XCTAssertEqual(reader.readCalls, 2)
        XCTAssertEqual(
            sut.pasteSession.preview,
            .ready(.text(full: "第二条", summary: "第二条", isLink: false))
        )
    }

    @MainActor
    func testInAppCopyWhileKeyboardRemainsVisibleRearmsAfterCloseAndInput() async throws {
        let reader = AutoPreviewTestReader(changeCount: 30, text: "初始内容")
        let sut = await makeOwner(reader: reader)

        sut.pasteSession.noteAppearance()
        sut.refreshPasteToolbar()
        try await waitUntil { sut.pastePreviewView != nil }

        // User closes the bar, then types; keyboard stays visible (no noteAppearance).
        sut.pasteSession.closePreview()
        sut.pasteSession.noteCountedInput()
        sut.refreshPasteToolbar()
        XCTAssertNil(sut.pastePreviewView)

        // Host app copies new content while keyboard remains open.
        reader.update(changeCount: 31, text: "常驻新复制")
        NotificationCenter.default.post(name: UIPasteboard.changedNotification, object: nil)
        sut.refreshPasteToolbar()
        try await waitUntil { sut.pastePreviewView != nil && reader.readCalls >= 2 }

        XCTAssertEqual(reader.readCalls, 2)
        XCTAssertEqual(
            sut.pasteSession.preview,
            .ready(.text(full: "常驻新复制", summary: "常驻新复制", isLink: false))
        )
    }

    @MainActor
    func testCloseHapticReadsUpdatedUserIntensityImmediately() async throws {
        let reader = AutoPreviewTestReader(changeCount: 40, text: "震动测试")
        let sut = await makeOwner(reader: reader)
        let defaults = sut.sharedDefaults!
        defaults.set(true, forKey: KeyboardFeedbackSettingsKey.hapticEnabled)
        KeyboardFeedbackSettingsStore.writeContinuousIntensity(0.25, in: defaults)
        sut.refreshCachedSettings(source: "testSetup")
        XCTAssertEqual(sut.cachedHapticIntensity, 0.25, accuracy: 0.001)

        sut.pasteSession.noteAppearance()
        sut.refreshPasteToolbar()
        try await waitUntil { sut.pastePreviewView != nil }

        // User changes haptic intensity in settings without triggering viewDidAppear.
        KeyboardFeedbackSettingsStore.writeContinuousIntensity(0.9, in: defaults)

        let preview = try XCTUnwrap(sut.pastePreviewView)
        XCTAssertNotNil(sut.pastePreviewView?.findPasteCloseButtonForAutoPreviewTests())
        preview.onClose?()

        XCTAssertEqual(sut.cachedHapticIntensity, 0.9, accuracy: 0.001)
        XCTAssertEqual(sut.appliedHapticHardwareStyle, .heavy)
    }

    @MainActor
    private func makeOwner(reader: any ClipboardPreviewReading) async -> PasteOwner {
        let owner = PasteOwner()
        owner.access = true
        let defaults = PasteMemoryDefaults()
        defaults.set(true, forKey: KeyboardInputSettingsKey.clipboardPreviewEnabled)
        owner.sharedDefaults = defaults
        owner.loadViewIfNeeded()
        owner.controller = KeyboardController()
        owner.pasteSession.previewReader = reader
        owner.pasteSession.suppressStore = PastePreviewSuppressStore(defaults: defaults)
        owner.controller.textClient = PasteClient()
        owner.cachedPasteToolbarEnabled = true
        owner.view.frame = CGRect(x: 0, y: 0, width: 390, height: 288)
        owner.setupRootStack()
        owner.reloadKeyboard()
        owner.isKeyboardUIInstalled = true
        owner.installPasteInputObservation()
        owner.observeExtensionHostLifecycle()
        owner.view.layoutIfNeeded()
        owner.rootStack.layoutIfNeeded()
        return owner
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 2.0,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "Timed out waiting for condition")
    }
}

private nonisolated final class AutoPreviewTestReader: ClipboardPreviewReading, Sendable {
    private struct State: Sendable {
        var currentCount: Int
        var currentText: String
        var reads = 0
    }
    private let state: OSAllocatedUnfairLock<State>

    init(changeCount: Int, text: String) {
        self.state = OSAllocatedUnfairLock(initialState: State(currentCount: changeCount, currentText: text))
    }

    var readCalls: Int {
        state.withLock { $0.reads }
    }

    func update(changeCount: Int, text: String) {
        state.withLock {
            $0.currentCount = changeCount
            $0.currentText = text
        }
    }

    func changeCount() -> Int? {
        state.withLock { $0.currentCount }
    }

    func read() -> ClipboardPreviewResult {
        let text = state.withLock {
            $0.reads += 1
            return $0.currentText
        }
        return .text(full: text, summary: text, isLink: false)
    }
}

extension UIView {
    fileprivate func findPasteCloseButtonForAutoPreviewTests() -> UIButton? {
        if let button = self as? UIButton, accessibilityIdentifier == "keyboard.paste.preview.close" {
            return button
        }
        for child in subviews {
            if let found = child.findPasteCloseButtonForAutoPreviewTests() { return found }
        }
        return nil
    }
}
