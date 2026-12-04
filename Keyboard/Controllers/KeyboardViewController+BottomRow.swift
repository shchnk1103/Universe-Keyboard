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
        nextKeyboardButton = makeKeyButton(
            title: "",
            action: #selector(handleInputModeList(from:with:))
        )
        applyFunctionKeySymbol("globe", to: nextKeyboardButton)

        let pageSwitchButton = makeKeyButton(
            title: pageSwitchTitle,
            action: #selector(toggleKeyboardPage(_:))
        )
        if pageSwitchTitle == "😊" {
            configureEmojiSwitchButton(pageSwitchButton)
        }
        let spaceButton = makeKeyButton(
            title: spaceButtonTitle,
            action: #selector(insertSpace(_:))
        )
        returnButton = makeKeyButton(
            title: "",
            action: #selector(insertReturn(_:))
        )

        applyKeyStyle(.function, to: nextKeyboardButton)
        nextKeyboardButton.tintColor = .label
        applyKeyStyle(.function, to: pageSwitchButton)
        applyKeyStyle(.space, to: spaceButton)
        applyKeyStyle(.returnKey, to: returnButton)
        updateReturnKeyAppearance()

        var slots = [
            KeyboardWeightedSlot(nextKeyboardButton, width: primaryFunctionKeyWidth),
            KeyboardWeightedSlot(pageSwitchButton, width: primaryFunctionKeyWidth),
        ]

        // Leading-side slot, immediately before the space key.
        // 方案 A（URL-MODE-ENGLISH-IMPL-001）：地址类字段前槽放中/英切换键（46pt）；
        // 被替换的 `/` 在 123 数字页可达，`@` 在英文符号页可达。普通字段仍是输入模式切换键。
        let addressLike = shouldShowEmailShortcutKeys || shouldShowURLShortcutKeys
        if addressLike {
            let toggleButton = addressLikeModeToggle()
            slots.append(KeyboardWeightedSlot(toggleButton, width: primaryFunctionKeyWidth))
        } else {
            let inputModeButton = makeKeyButton(
                title: inputModeButtonTitle,
                action: #selector(toggleInputMode(_:))
            )
            applyKeyStyle(.function, to: inputModeButton)
            slots.append(KeyboardWeightedSlot(inputModeButton, width: primaryFunctionKeyWidth))
        }

        // Add the trackpad-like cursor gesture to the space key. The tap action belongs to the
        // button itself, while the long-press gesture enters cursor movement mode.
        // UILongPressGestureRecognizer defaults to cancelsTouchesInView = true, which correctly
        // prevents the underlying touchUpInside (space insertion) once the long press is recognized.
        let spaceLongPress = UILongPressGestureRecognizer(
            target: self, action: #selector(handleSpaceCursorLongPress(_:)))
        spaceButton.addGestureRecognizer(spaceLongPress)
        slots.append(KeyboardWeightedSlot(spaceButton))

        // Trailing-side shortcut slot, immediately after the space key.
        if showEmail {
            let dotButton = makeKeyButton(title: ".", action: #selector(insertDirectText(_:)))
            applyKeyStyle(.function, to: dotButton)
            slots.append(KeyboardWeightedSlot(dotButton, width: 40))
        } else if showURL {
            let dotComButton = makeKeyButton(title: ".com", action: #selector(insertDirectText(_:)))
            applyKeyStyle(.function, to: dotComButton)
            slots.append(KeyboardWeightedSlot(dotComButton, width: 60))
        }

        if includeDelete {
            let deleteButton = makeDeleteButton()
            slots.append(KeyboardWeightedSlot(deleteButton, width: primaryFunctionKeyWidth))
        }

        slots.append(KeyboardWeightedSlot(returnButton, width: KeyboardSurfaceComposer.returnKeyWidth))
        let row = KeyboardSurfaceComposer.makeWeightedRow(slots, spacing: keyHorizontalSpacing)
        preferredRowHeightConstraint(for: row).isActive = true
        return row
    }

    /// 地址类字段前槽的中/英切换键（方案 A）：复用普通字段的输入模式切换键外观与动作，
    /// 首次进入时展示「英」（自动切英文后的当前模式），点击后在会话内手动切换。
    func addressLikeModeToggle() -> UIButton {
        let toggleButton = makeKeyButton(
            title: inputModeButtonTitle,
            action: #selector(toggleInputMode(_:))
        )
        applyKeyStyle(.function, to: toggleButton)
        toggleButton.accessibilityIdentifier = "addressLikeModeToggle"
        toggleButton.accessibilityLabel = "中/英切换"
        toggleButton.accessibilityHint = "中/英切换。"
        return toggleButton
    }

    /// 数字/二级符号页底部功能行。
    ///
    /// 系统会在键盘外侧提供地球键和语音入口，这里只保留页内常用功能：
    /// 回到当前语言字母页、进入表情页、空格、动态 Return。
    func makeSymbolicBottomRow(languageTitle: String) -> UIStackView {
        let languageButton = makeKeyButton(
            title: languageTitle,
            action: #selector(switchToLettersPage(_:))
        )
        let emojiButton = makeKeyButton(
            title: "😊",
            action: #selector(switchToEmojiPage(_:))
        )
        configureEmojiSwitchButton(emojiButton)
        let spaceButton = makeKeyButton(
            title: "space",
            action: #selector(insertSpace(_:))
        )
        returnButton = makeKeyButton(
            title: "",
            action: #selector(insertReturn(_:))
        )

        applyKeyStyle(.function, to: languageButton)
        applyKeyStyle(.function, to: emojiButton)
        emojiButton.tintColor = .label
        applyKeyStyle(.space, to: spaceButton)
        applyKeyStyle(.returnKey, to: returnButton)
        updateReturnKeyAppearance()
        languageButton.titleLabel?.adjustsFontSizeToFitWidth = true
        languageButton.titleLabel?.minimumScaleFactor = 0.65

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

    /// 使用模板 SF Symbol 代替彩色 emoji 字形，使表情切换键跟随功能键文字颜色。
    func configureEmojiSwitchButton(_ button: UIButton) {
        let image = UIImage(systemName: "face.smiling")?.withRenderingMode(.alwaysTemplate)
        button.setTitle(nil, for: .normal)
        button.setImage(image, for: .normal)
        button.setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: functionKeySymbolPointSize, weight: .regular),
            forImageIn: .normal
        )
        button.tintColor = .label
        button.accessibilityLabel = "表情键盘"
        button.accessibilityHint = "切换到表情键盘。"
    }
}
