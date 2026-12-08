import KeyboardPreviewUI
import UIKit
import XCTest

@testable import KeyboardCore

/// UI-106-CAPSLOCK-ICON-001: 26-key Shift / Caps Lock uses SF Symbols
/// (`shift` / `shift.fill` / `capslock.fill`) with Option 1 bright-plate styling.
nonisolated final class ShiftCapsLockIconContractTests: XCTestCase {
    @MainActor
    func testShiftButtonUsesOption1SFSymbolsAndBrightActivePlates() throws {
        let sut = KeyboardViewController()
        sut.loadViewIfNeeded()
        _ = sut.makeLetterThirdRow()
        let shift = try XCTUnwrap(sut.shiftButton)

        assertSymbol(shift, named: "shift")
        XCTAssertNil(shift.title(for: .normal))
        XCTAssertEqual(
            shift.preferredSymbolConfigurationForImage(in: .normal),
            UIImage.SymbolConfiguration(pointSize: 22, weight: .regular))
        XCTAssertEqual(shift.accessibilityLabel, "大写")
        XCTAssertEqual(shift.accessibilityValue, "关闭")
        if let key = shift as? KeyboardKeyButton {
            XCTAssertEqual(key.visualStyle, .function)
        }

        sut.controller.state.shiftState = .singleUse
        sut.updateShiftButtonAppearance()
        assertSymbol(shift, named: "shift.fill")
        XCTAssertNil(shift.title(for: .normal))
        XCTAssertEqual(shift.tintColor, UIColor.label)
        XCTAssertEqual(shift.accessibilityValue, "单次大写")
        if let key = shift as? KeyboardKeyButton {
            XCTAssertEqual(key.visualStyle, .character)
        }
        XCTAssertEqual(
            shift.backgroundColor,
            KeyboardKeyStyler.characterKeyColor.resolvedColor(with: shift.traitCollection))

        sut.controller.state.shiftState = .capsLock
        sut.updateShiftButtonAppearance()
        assertSymbol(shift, named: "capslock.fill")
        XCTAssertNil(shift.title(for: .normal))
        XCTAssertEqual(shift.tintColor, UIColor.label)
        XCTAssertEqual(shift.accessibilityValue, "大写锁定")
        if let key = shift as? KeyboardKeyButton {
            XCTAssertEqual(key.visualStyle, .character)
        }
        XCTAssertEqual(
            shift.backgroundColor,
            KeyboardKeyStyler.characterKeyColor.resolvedColor(with: shift.traitCollection))

        // Returning to .off restores outline + function plate.
        sut.controller.state.shiftState = .off
        sut.updateShiftButtonAppearance()
        assertSymbol(shift, named: "shift")
        if let key = shift as? KeyboardKeyButton {
            XCTAssertEqual(key.visualStyle, .function)
        }
    }

    @MainActor
    func testShiftFaceFactoryDefaultsToOutlineShiftSymbol() {
        XCTAssertEqual(KeyboardKeyFace.shift.systemSymbol, "shift")
        XCTAssertEqual(KeyboardKeyFace.shift.title, "")
        XCTAssertEqual(KeyboardKeyFace.shift.style, .function)
    }

    @MainActor
    private func assertSymbol(
        _ button: UIButton,
        named name: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let expected = UIImage(systemName: name)?.withRenderingMode(.alwaysTemplate)
        XCTAssertEqual(
            button.image(for: .normal)?.pngData(),
            expected?.pngData(),
            "expected SF Symbol \(name)",
            file: file,
            line: line)
    }
}
