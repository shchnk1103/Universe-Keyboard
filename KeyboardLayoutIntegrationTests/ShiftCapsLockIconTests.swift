import KeyboardPreviewUI
import UIKit
import XCTest

@testable import KeyboardCore

/// UI-106-CAPSLOCK-ICON-001: live layout controller applies Option 1 Shift icons.
nonisolated final class ShiftCapsLockIconTests: XCTestCase {
    @MainActor
    func testMakeLetterThirdRowShiftSymbolsMatchShiftState() throws {
        let suite = "uk.shiftcaps.icon.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: SeasonalTheme.storageKey)
        let owner = ShiftIconLayoutController()
        owner.sharedDefaults = defaults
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
        assertSymbol(shift, named: "shift")
        XCTAssertNil(shift.title(for: .normal))
        XCTAssertEqual(
            shift.preferredSymbolConfigurationForImage(in: .normal),
            UIImage.SymbolConfiguration(pointSize: 18, weight: .regular))
        XCTAssertEqual(shift.accessibilityLabel, "大写")
        // Initial build refreshes accessibilityValue for .off.
        XCTAssertEqual(shift.accessibilityValue, "关闭")
        let key = try XCTUnwrap(shift as? KeyboardKeyButton)
        XCTAssertEqual(key.visualStyle, .function)

        owner.controller.state.shiftState = .singleUse
        owner.updateShiftButtonAppearance()
        assertSymbol(shift, named: "shift.fill")
        XCTAssertNil(shift.title(for: .normal))
        XCTAssertEqual(key.visualStyle, .character)
        // 图标色跟键面字色同源：主题关闭时它就是 `.label`，
        // 节日开启时是那套节日字色。断言跟取色入口对齐，不写死 `.label`，
        // 否则用例会随共享存储里的节日开关飘。
        XCTAssertEqual(
            shift.tintColor.resolvedColor(with: shift.traitCollection),
            KeyboardKeyStyler.characterKeyTitleColor.resolvedColor(with: shift.traitCollection))
        XCTAssertEqual(
            shift.backgroundColor?.resolvedColor(with: shift.traitCollection),
            KeyboardKeyStyler.characterKeyColor.resolvedColor(with: shift.traitCollection))

        owner.controller.state.shiftState = .capsLock
        owner.updateShiftButtonAppearance()
        assertSymbol(shift, named: "capslock.fill")
        XCTAssertNil(shift.title(for: .normal))
        XCTAssertEqual(key.visualStyle, .character)
        XCTAssertEqual(
            shift.tintColor.resolvedColor(with: shift.traitCollection),
            KeyboardKeyStyler.characterKeyTitleColor.resolvedColor(with: shift.traitCollection))
        XCTAssertEqual(
            shift.backgroundColor?.resolvedColor(with: shift.traitCollection),
            KeyboardKeyStyler.characterKeyColor.resolvedColor(with: shift.traitCollection))
        XCTAssertNotEqual(
            shift.backgroundColor?.resolvedColor(with: shift.traitCollection),
            UIColor.label.resolvedColor(with: shift.traitCollection),
            "Caps Lock must use bright character plate, not the old .active inverted plate")

        owner.controller.state.shiftState = .off
        owner.updateShiftButtonAppearance()
        assertSymbol(shift, named: "shift")
        XCTAssertEqual(key.visualStyle, .function)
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

@MainActor
private final class ShiftIconLayoutController: KeyboardViewController {
    override func viewDidLoad() {
        // Layout-only fixture; no engine bootstrap.
    }
}
