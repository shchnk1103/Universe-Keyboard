import XCTest

final class KeyAccessibilityContractTests: XCTestCase {
    /// Keyboard.appex cannot host ordinary XCTest, so these contracts pin the
    /// AX publication rules that XCUITest `app.keys` depends on.
    func testKeyButtonsRemainIndependentAccessibilityElements() throws {
        let accessibility = try sourceFile(
            "Keyboard/Controllers/KeyboardViewController+KeyAccessibility.swift"
        )
        let factory = try sourceFile(
            "Keyboard/Controllers/KeyboardViewController+KeyFactory.swift"
        )
        let rows = try sourceFile(
            "Keyboard/Controllers/KeyboardViewController+Rows.swift"
        )
        let bottom = try sourceFile(
            "Keyboard/Controllers/KeyboardViewController+BottomRow.swift"
        )

        XCTAssertTrue(accessibility.contains("button.isAccessibilityElement = true"))
        XCTAssertTrue(accessibility.contains("button.accessibilityTraits = .keyboardKey"))
        XCTAssertTrue(accessibility.contains("accessibilityIdentifier = \"delete\""))
        XCTAssertTrue(accessibility.contains("accessibilityIdentifier = \"space\""))
        XCTAssertTrue(accessibility.contains("accessibilityIdentifier = \"return\""))
        XCTAssertTrue(accessibility.contains("accessibilityIdentifier = \"nextKeyboard\""))
        XCTAssertTrue(accessibility.contains("accessibilityLabel = NSLocalizedString(\"删除\""))
        XCTAssertTrue(accessibility.contains("accessibilityLabel = NSLocalizedString(\"空格\""))
        XCTAssertTrue(accessibility.contains("accessibilityLabel = NSLocalizedString(\"切换键盘\""))
        XCTAssertTrue(factory.contains("configureKeyAccessibility(button, title: title, action: action)"))
        XCTAssertTrue(rows.contains("button.accessibilityIdentifier = key"))
        XCTAssertTrue(bottom.contains("handleInputModeList(from:with:)"))
        XCTAssertTrue(bottom.contains("insertSpace"))
        XCTAssertTrue(bottom.contains("insertReturn"))
    }

    func testTouchRoutingOverlayDoesNotOccupyAccessibilitySpace() throws {
        let source = try sourceFile(
            "Keyboard/Controllers/KeyboardInputHitAreaStackView.swift"
        )

        XCTAssertTrue(source.contains("isAccessibilityElement = false"))
        XCTAssertTrue(source.contains("accessibilityElementsHidden = false"))
        XCTAssertTrue(source.contains("get { .null }"))
        XCTAssertFalse(
            source.contains("accessibilityElementsHidden = true"),
            "A covering overlay that hides contained AX elements also conceals sibling keys from the AX tree."
        )
        XCTAssertFalse(
            source.contains("insertText("),
            "Key accessibility must not inject host text."
        )
        XCTAssertFalse(source.contains("UIPasteboard"))
        XCTAssertFalse(source.contains("setMarkedText"))
        XCTAssertFalse(source.contains("documentContext"))
    }

    func testKeyActionPathStaysOnUIKitTargets() throws {
        let factory = try sourceFile(
            "Keyboard/Controllers/KeyboardViewController+KeyFactory.swift"
        )
        let actions = try sourceFile(
            "Keyboard/Controllers/KeyboardViewController+InputActions.swift"
        )

        XCTAssertTrue(factory.contains("button.addTarget(self, action: action, for: .touchUpInside)"))
        XCTAssertTrue(actions.contains("controller.handle(.insertKey(key))"))
        XCTAssertFalse(actions.contains("UIPasteboard"))
        XCTAssertFalse(actions.contains("insertText("))
    }

    func testProductionPasteReadAndInsertionBoundaries() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let keyboard = root.appendingPathComponent("Keyboard")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: keyboard, includingPropertiesForKeys: nil))
        // PASTE-BAR-B-CODE-001: the encrypted preview store is the second, explicit
        // exception for `FileManager`; it may never touch the pasteboard.
        let fileManagerAllowed: Set<String> = [
            "ClipboardPreviewReader.swift", "PastePreviewPersistence.swift",
        ]
        for case let file as URL in files where ["swift", "m"].contains(file.pathExtension) {
            let source = try String(contentsOf: file, encoding: .utf8)
            if file.lastPathComponent != "ClipboardPreviewReader.swift" {
                XCTAssertFalse(source.contains("UIPasteboard"), file.path)
            } else {
                for forbidden in ["Logger", "print(", "UserDefaults", "FileManager", "App Group"] {
                    XCTAssertFalse(source.contains(forbidden), "Forbidden reader dependency: \(forbidden)")
                }
            }
            if file.lastPathComponent == "PastePreviewPersistence.swift" {
                XCTAssertFalse(source.contains("UIPasteboard"), file.path)
                XCTAssertFalse(source.contains("UIPasteControl"), file.path)
            }
            // Scope: inside Keyboard/Services only the reader and the encrypted
            // store may use FileManager (other controllers already did before
            // this packet).
            if file.deletingLastPathComponent().lastPathComponent == "Services",
                !fileManagerAllowed.contains(file.lastPathComponent)
            {
                XCTAssertFalse(
                    source.contains("FileManager"), "FileManager belongs to the two allowed services: \(file.path)")
            }
            XCTAssertFalse(source.contains("UIPasteControl"), file.path)
            if file.lastPathComponent != "UITextDocumentProxyAdapter.swift" {
                XCTAssertFalse(source.contains("proxy.insertText("), file.path)
                XCTAssertFalse(source.contains("textDocumentProxy.insertText("), file.path)
                XCTAssertFalse(source.contains("textClient.insertText("), file.path)
            }
        }
    }

    func testClipboardPreviewSettingsAndPolicyDiscloseOptIn() throws {
        let settings = try sourceFile("Universe Keyboard/Views/Settings/SettingsTab.swift")
        XCTAssertTrue(settings.contains("显示剪贴板预览"))
        XCTAssertTrue(settings.contains("关闭时不读取，也不触发系统弹窗，键盘上不显示粘贴条，也不能从键盘粘贴。"))
        XCTAssertTrue(settings.contains("粘贴需要系统完全访问。开关和完全访问都开启时，键盘出现时会自动读取一次剪贴板，"))
        XCTAssertTrue(settings.contains("键盘停留期间你新复制的内容会自动刷新预览；"))
        XCTAssertTrue(settings.contains("预览内容由本机加密保存最多十分钟，粘贴、关闭或超时即删除，不上传。"))
        XCTAssertTrue(settings.contains("打开系统设置"))
        XCTAssertFalse(settings.contains("开启开关也不会在未点按粘贴时读取剪贴板"))
        // The tap-only read claim must not come back.
        XCTAssertFalse(settings.contains("键盘只在你点按「点按粘贴」时读取一次剪贴板"))
        XCTAssertFalse(settings.contains("之后同一内容由本机加密保存最多十分钟"))
        let privacyData = try sourceFile("Universe Keyboard/Views/Settings/PrivacyDataView.swift")
        XCTAssertTrue(privacyData.contains("键盘出现时会自动读取一次剪贴板文字"))
        XCTAssertTrue(privacyData.contains("键盘停留期间新复制的内容会自动刷新预览"))
        XCTAssertTrue(privacyData.contains("预览正文加密保存在本机，最多十分钟"))
        XCTAssertFalse(privacyData.contains("内容只在内存里，不保存"))
        XCTAssertFalse(privacyData.contains("键盘每次出现最多读取一次剪贴板文字"))
        let privacy = try sourceFile("docs/PRIVACY_POLICY.md")
        XCTAssertTrue(privacy.contains("The keyboard reads clipboard text only when both Full Access"))
        XCTAssertTrue(privacy.contains("the keyboard reads the clipboard automatically once when it appears"))
        XCTAssertTrue(privacy.contains("the preview refreshes automatically"))
        XCTAssertTrue(privacy.contains("The preview body is stored encrypted on this device"))
        XCTAssertTrue(privacy.contains("after ten minutes"))
        XCTAssertFalse(privacy.contains("Clipboard content is read only after the user taps Paste"))
        XCTAssertFalse(privacy.contains("reading happens exactly once when that entry is tapped"))
    }

    func testPastePreviewKeyNotCompiledIntoSource() throws {
        let source = try sourceFile("Keyboard/Services/PastePreviewPersistence.swift")
        // A hard-coded 32-byte key would show up as a 64-char hex literal.
        let hexLiteral = try NSRegularExpression(pattern: "[0-9a-fA-F]{64}")
        let range = NSRange(source.startIndex..., in: source)
        XCTAssertEqual(hexLiteral.numberOfMatches(in: source, range: range), 0)
    }

    private func sourceFile(_ relativePath: String) throws -> String {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let repositoryRoot = testsDirectory.deletingLastPathComponent()
        return try String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }
}
