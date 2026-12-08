import XCTest

/// UI-106-CAPSLOCK-ICON-001: pin Option 1 Shift / Caps Lock SF Symbol names in source.
final class ShiftCapsLockIconContractTests: XCTestCase {
    func testDisplayUsesOption1ShiftSFSymbolNames() throws {
        let display = try sourceFile("Keyboard/Controllers/KeyboardViewController+Display.swift")
        XCTAssertTrue(display.contains("var shiftButtonSymbolName: String"))
        XCTAssertTrue(display.contains("return \"shift\""))
        XCTAssertTrue(display.contains("return \"shift.fill\""))
        XCTAssertTrue(display.contains("return \"capslock.fill\""))
        XCTAssertTrue(display.contains("applyFunctionKeySymbol(shiftButtonSymbolName, to: shiftButton)"))
        XCTAssertTrue(display.contains("case .singleUse, .capsLock:"))
        XCTAssertFalse(display.contains("\"⇧\""))
        XCTAssertFalse(display.contains("\"⇪\""))
        XCTAssertFalse(
            display.contains("applyKeyStyle(.active, to: shiftButton)"),
            "Caps Lock must not use the old inverted .active plate under Option 1")
    }

    func testPreviewFaceDefaultsToOutlineShiftSymbol() throws {
        let face = try sourceFile(
            "Packages/KeyboardPreviewUI/Sources/KeyboardPreviewUI/KeyboardKeyFace.swift")
        XCTAssertTrue(face.contains("systemSymbol: \"shift\""))
        XCTAssertTrue(face.contains("public static let shift = KeyboardKeyFace("))
        XCTAssertFalse(face.contains("func shift(_ title: String)"))
    }

    func testReuseClearsFunctionSymbolImage() throws {
        let button = try sourceFile(
            "Packages/KeyboardPreviewUI/Sources/KeyboardPreviewUI/KeyboardKeyButton.swift")
        XCTAssertTrue(button.contains("setImage(nil, for: .normal)"))
        XCTAssertTrue(button.contains("setPreferredSymbolConfiguration(nil, forImageIn: .normal)"))
        let applier = try sourceFile(
            "Packages/KeyboardPreviewUI/Sources/KeyboardPreviewUI/KeyboardKeyFace.swift")
        XCTAssertTrue(
            applier.contains(
                "Recycled chrome keys may still carry an SF Symbol; clear it before"))
    }

    private func sourceFile(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }
}
