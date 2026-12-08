import KeyboardPreviewUI
import UIKit
import XCTest

@testable import KeyboardCore

/// UI-106-CAPSLOCK-ICON-001: live layout controller applies Option 1 Shift icons.
nonisolated final class ShiftCapsLockIconTests: XCTestCase {
    @MainActor
    func testMakeLetterThirdRowShiftSymbolsMatchShiftState() throws {
        let owner = ShiftIconLayoutController()
        owner.loadViewIfNeeded()
        var state = KeyboardState()
        state.inputMode = .english
        owner.controller = KeyboardController(state: state)
        owner.cachedLayoutStyle = .twentySixKey
        owner.cachedT9ReadinessMatched = true
        owner.view.frame = CGRect(x: 0, y: 0, width: 390, height: owner.preferredKeyboardHeight)
        owner.setupRootStack()
        owner.reloadKeyboard()

        let shift = try XCTUnwrap(owner.shiftButton)
        XCTAssertEqual(
            shift.image(for: .normal)?.pngData(),
            UIImage(systemName: "shift")?.withRenderingMode(.alwaysTemplate).pngData())
        XCTAssertNil(shift.title(for: .normal))
        XCTAssertEqual(shift.accessibilityLabel, "大写")
        XCTAssertEqual(shift.accessibilityValue, "关闭")

        owner.controller.state.shiftState = .singleUse
        owner.updateShiftButtonAppearance()
        XCTAssertEqual(
            shift.image(for: .normal)?.pngData(),
            UIImage(systemName: "shift.fill")?.withRenderingMode(.alwaysTemplate).pngData())
        XCTAssertEqual(shift.tintColor, .label)

        owner.controller.state.shiftState = .capsLock
        owner.updateShiftButtonAppearance()
        XCTAssertEqual(
            shift.image(for: .normal)?.pngData(),
            UIImage(systemName: "capslock.fill")?.withRenderingMode(.alwaysTemplate).pngData())
        XCTAssertEqual(shift.tintColor, .label)
        XCTAssertNotEqual(
            shift.backgroundColor?.cgColor,
            UIColor.label.resolvedColor(with: shift.traitCollection).cgColor,
            "Caps Lock must use bright character plate, not the old .active inverted plate")
    }
}

@MainActor
private final class ShiftIconLayoutController: KeyboardViewController {
    override func viewDidLoad() {
        // Layout-only fixture; no engine bootstrap.
    }
}
