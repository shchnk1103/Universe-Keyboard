import KeyboardCore
import KeyboardPreviewUI
import UIKit

extension KeyboardViewController {
    // MARK: === 底部功能行 ===

    /// Builds the keyboard's bottom row: globe, page switch, input-mode or shortcut keys,
    /// space, optional delete, and return.
    ///
    /// The exact set of keys changes with the host text field type. Email fields get `@` and `.`;
    /// URL fields get `/` and `.com`; normal text fields get the Chinese/English input-mode toggle.
    ///
    /// The space key is intentionally configured in this file with two behaviors:
    /// tapping inserts a space, while horizontal panning is handled by
    /// `handleSpaceCursorPan(_:)` to move the host text cursor.
    func makeBottomRow(pageSwitchTitle: String, includeDelete: Bool) -> UIStackView {
        // These flags are derived from the current UIKeyboardType and decide whether the bottom row
        // should expose text-field-specific shortcut keys.
        let showEmail = shouldShowEmailShortcutKeys
        let showURL = shouldShowURLShortcutKeys

        // System-required input-mode switch key. iOS expects third-party keyboards to provide a way
        // to move to the next keyboard, so this uses `handleInputModeList(from:with:)` directly.
        nextKeyboardButton = makeChromeKeyButton(
            .globe, action: #selector(handleInputModeList(from:with:)))
        // 地球键是模板图标：tint 要跟功能键字色，节日态才不会留一个黑图标。
        nextKeyboardButton.tintColor = KeyboardKeyStyler.titleColor(for: .function)

        let pageSwitchButton: UIButton
        if pageSwitchTitle == "😊" {
            pageSwitchButton = makeChromeKeyButton(
                .emojiSwitch, action: #selector(toggleKeyboardPage(_:)))
        } else {
            pageSwitchButton = makeChromeKeyButton(
                .pageSwitch(pageSwitchTitle), action: #selector(toggleKeyboardPage(_:)))
        }
        let spaceButton = makeChromeKeyButton(
            .space(spaceButtonTitle), action: #selector(insertSpace(_:)))
        returnButton = makeChromeKeyButton(.returnKey, action: #selector(insertReturn(_:)))
        updateReturnKeyAppearance()

        // Leading-side slot, immediately before the space key.
        // 方案 A（URL-MODE-ENGLISH-IMPL-001）：地址类字段前槽放中/英切换键（46pt）；
        // 被替换的 `/` 在 123 数字页可达，`@` 在英文符号页可达。普通字段仍是输入模式切换键。
        let addressLike = shouldShowEmailShortcutKeys || shouldShowURLShortcutKeys
        let leadingButton: UIButton
        if addressLike {
            leadingButton = addressLikeModeToggle()
        } else {
            leadingButton = makeChromeKeyButton(
                .inputMode(inputModeButtonTitle), action: #selector(toggleInputMode(_:)))
        }

        // Add the trackpad-like cursor gesture to the space key. The tap action belongs to the
        // button itself, while the long-press gesture enters cursor movement mode.
        // UILongPressGestureRecognizer defaults to cancelsTouchesInView = true, which correctly
        // prevents the underlying touchUpInside (space insertion) once the long press is recognized.
        let spaceLongPress = UILongPressGestureRecognizer(
            target: self, action: #selector(handleSpaceCursorLongPress(_:)))
        spaceButton.addGestureRecognizer(spaceLongPress)

        // Trailing-side shortcut slot, immediately after the space key.
        var trailing: (view: UIView, width: CGFloat)?
        if showEmail {
            let dotButton = makeKeyButton(title: ".", action: #selector(insertDirectText(_:)))
            applyKeyStyle(.function, to: dotButton)
            trailing = (dotButton, 40)
        } else if showURL {
            let dotComButton = makeKeyButton(title: ".com", action: #selector(insertDirectText(_:)))
            applyKeyStyle(.function, to: dotComButton)
            trailing = (dotComButton, 60)
        }
        let deleteButton = includeDelete ? makeDeleteButton() : nil
        return KeyboardSurfaceComposer.assembleBottomRow(
            // Same reason as the nine-key row: an invisible globe key must not
            // keep a fixed width in the row.
            globe: needsInputModeSwitchKey ? nextKeyboardButton : nil,
            pageSwitch: pageSwitchButton,
            leading: leadingButton,
            space: spaceButton,
            trailing: trailing,
            delete: deleteButton,
            returnKey: returnButton,
            spacing: keyHorizontalSpacing,
            functionWidth: primaryFunctionKeyWidth,
            rowHeight: keyboardChromeRowHeight
        )
    }

    /// 地址类字段前槽的中/英切换键（方案 A）：复用普通字段的输入模式切换键外观与动作，
    /// 首次进入时展示「英」（自动切英文后的当前模式），点击后在会话内手动切换。
    func addressLikeModeToggle() -> UIButton {
        let toggleButton = makeChromeKeyButton(
            .inputMode(inputModeButtonTitle), action: #selector(toggleInputMode(_:)))
        toggleButton.accessibilityIdentifier = "addressLikeModeToggle"
        toggleButton.accessibilityLabel = NSLocalizedString("中/英切换", comment: "Keyboard extension UI copy")
        toggleButton.accessibilityHint = NSLocalizedString("中/英切换。", comment: "Keyboard extension UI copy")
        return toggleButton
    }

    /// 数字/二级符号页底部功能行。
    ///
    /// 系统会在键盘外侧提供地球键和语音入口，这里只保留页内常用功能：
    /// 回到当前语言字母页、进入表情页、空格、动态 Return。
    func makeSymbolicBottomRow(languageTitle: String) -> UIStackView {
        let languageButton = makeChromeKeyButton(
            .lettersPage(languageTitle), action: #selector(switchToLettersPage(_:)))
        let emojiButton = makeChromeKeyButton(
            .emojiSwitch, action: #selector(switchToEmojiPage(_:)))
        emojiButton.tintColor = KeyboardKeyStyler.titleColor(for: .function)
        let spaceButton = makeChromeKeyButton(
            .space("space"), action: #selector(insertSpace(_:)))
        returnButton = makeChromeKeyButton(.returnKey, action: #selector(insertReturn(_:)))
        updateReturnKeyAppearance()

        let spaceLongPress = UILongPressGestureRecognizer(
            target: self, action: #selector(handleSpaceCursorLongPress(_:)))
        spaceButton.addGestureRecognizer(spaceLongPress)

        let row = KeyboardSurfaceComposer.makeWeightedRow(
            [
                KeyboardWeightedSlot(languageButton, width: primaryFunctionKeyWidth),
                KeyboardWeightedSlot(emojiButton, width: primaryFunctionKeyWidth),
                KeyboardWeightedSlot(spaceButton),
                KeyboardWeightedSlot(returnButton, width: KeyboardSurfaceComposer.returnKeyWidth),
            ],
            spacing: keyHorizontalSpacing
        )
        preferredRowHeightConstraint(for: row).isActive = true
        return row
    }

}
