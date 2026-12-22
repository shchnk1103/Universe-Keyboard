import KeyboardCore
import KeyboardPreviewUI
import UIKit

/// Nine-key pad plus the semantic rows used by touch geometry.
///
/// The layout factory already knows which keys form each row and column. Keep
/// that knowledge here instead of asking the hit tester to reverse-engineer a
/// nested `UIStackView` tree from transient frames.
final class T9NineKeyChromeHost: UIStackView {
    struct TouchColumn {
        let container: UIStackView
        let rows: [[KeyboardKeyButton]]
    }

    private(set) var touchColumns: [TouchColumn] = []

    func configureTouchColumns(_ columns: [TouchColumn]) {
        touchColumns = columns
    }
}

extension KeyboardViewController {
    // MARK: === T9 九键（原生九宫格节奏）===

    /// Builds one equal-width five-column nine-key row (native 九宫格 rhythm).
    func makeT9GridRow(_ views: [UIView]) -> UIStackView {
        let row = KeyboardSurfaceComposer.makeEqualWidthRow(views, spacing: keyHorizontalSpacing)
        preferredRowHeightConstraint(for: row).isActive = true
        return row
    }

    /// Full Chinese nine-key chrome as one host view.
    ///
    /// Layout (closer to system 九宫格):
    /// ```
    /// [123] [，。？！] [ABC] [DEF] | [ ⌫ ]
    /// [#+=] [GHI] [JKL] [MNO] | [^_^ 颜表情]
    /// [中]  [PQRS][TUV][WXYZ] | ┌────┐
    /// [😊] [选拼音] [ 拼音 ]  | │ret │  ← return spans bottom two rows
    ///                         | └────┘
    /// ```
    /// Bottom row uses the same 4-column width rhythm as the letter pad
    /// (`emoji` and `选拼音` each one column; space spans two).
    /// RIME still receives digits 2–9 via letter-key identity (ADR 0018).
    func makeT9NineKeyChrome() -> [UIView] {
        let numbersButton = makeChromeKeyButton(
            .numbersPage, action: #selector(switchToNumbersPage(_:)))

        let punctuationButton = makeChromeKeyButton(
            .punctuation, action: #selector(insertT9CommonPunctuation(_:)))

        let symbolsButton = makeChromeKeyButton(
            .symbolsPage, action: #selector(switchToSymbolsPage(_:)))

        // 九键右列中间是文本颜表情键 `^_^`，与生产同款（不是 emoji 笑脸符号）。
        let kaomojiButton = makeChromeKeyButton(
            .kaomoji, action: #selector(insertKaomoji(_:)))

        let inputModeButton = makeChromeKeyButton(
            .inputMode(inputModeButtonTitle), action: #selector(toggleInputMode(_:)))

        let deleteButton = makeDeleteButton()

        returnButton = makeChromeKeyButton(.returnKey, action: #selector(insertReturn(_:)))
        updateReturnKeyAppearance()

        let bottom = makeT9BottomRow()
        let host = T9NineKeyChromeHost()
        let layout = KeyboardSurfaceComposer.assembleT9NineKeyChrome(
            host: host,
            controls: .init(
                numbers: numbersButton,
                punctuation: punctuationButton,
                abc: makeT9KeyButton(digit: "2", letters: "ABC"),
                def: makeT9KeyButton(digit: "3", letters: "DEF"),
                symbols: symbolsButton,
                ghi: makeT9KeyButton(digit: "4", letters: "GHI"),
                jkl: makeT9KeyButton(digit: "5", letters: "JKL"),
                mno: makeT9KeyButton(digit: "6", letters: "MNO"),
                inputMode: inputModeButton,
                pqrs: makeT9KeyButton(digit: "7", letters: "PQRS"),
                tuv: makeT9KeyButton(digit: "8", letters: "TUV"),
                wxyz: makeT9KeyButton(digit: "9", letters: "WXYZ"),
                delete: deleteButton,
                kaomoji: kaomojiButton,
                returnKey: returnButton,
                bottom: bottom
            ),
            horizontalSpacing: keyHorizontalSpacing,
            verticalSpacing: keySpacing,
            groupSpacing: keyboardGroupSpacing,
            rowHeight: keyboardChromeRowHeight
        )
        host.configureTouchColumns([
            .init(
                container: layout.leftStack,
                rows: [layout.row1, layout.row2, layout.row3, layout.bottom].map { row in
                    row.arrangedSubviews.compactMap { $0 as? KeyboardKeyButton }
                }
            ),
            .init(
                container: layout.rightStack,
                rows: [[deleteButton], [kaomojiButton], [returnButton]].compactMap { row in
                    let keys = row.compactMap { $0 as? KeyboardKeyButton }
                    return keys.isEmpty ? nil : keys
                }
            ),
        ])
        return [host]
    }

    /// Nine-key bottom row aligned to the left pad’s 4 equal columns:
    /// `[emoji | 选拼音 | space(span 2)]`.
    ///
    /// Globe is still created for `needsInputModeSwitchKey` (system may hide it).
    /// When visible it sits as an extra leading control without fixed 46pt chrome width.
    /// Delete/return live in the right column (return is double-height).
    func makeT9BottomRow() -> UIStackView {
        // Required by UIInputViewController when the system asks for a switch key.
        nextKeyboardButton = makeChromeKeyButton(
            .globe, action: #selector(handleInputModeList(from:with:)))
        // 地球键是模板图标：tint 要跟功能键字色，节日态才不会留一个黑图标。
        nextKeyboardButton.tintColor = KeyboardKeyStyler.titleColor(for: .function)
        // Keep in hierarchy for the system; stack collapses space while hidden.
        nextKeyboardButton.isHidden = !needsInputModeSwitchKey

        let emojiButton = makeChromeKeyButton(
            .emojiSwitch, action: #selector(switchToEmojiPage(_:)))
        emojiButton.tintColor = KeyboardKeyStyler.titleColor(for: .function)

        // The live state refresh supplies first/next wording and current value.
        // 读屏文案（标签与提示）来自共享键面描述。
        let selectPinyinButton = makeChromeKeyButton(
            .selectPinyin, action: #selector(t9SelectPinyin(_:)))
        t9SelectPinyinButton = selectPinyinButton
        updateSelectPinyinButtonAvailability()

        let spaceButton = makeChromeKeyButton(
            .space(spaceButtonTitle), action: #selector(insertSpace(_:)))
        t9SpaceButton = spaceButton
        let spaceLongPress = UILongPressGestureRecognizer(
            target: self,
            action: #selector(handleSpaceCursorLongPress(_:))
        )
        spaceButton.addGestureRecognizer(spaceLongPress)

        // 列宽在共享组装里：表情 = 选拼音 = 1 列，空格 = 2 列加一条间距。
        return KeyboardSurfaceComposer.assembleT9BottomRow(
            .init(
                // A hidden globe still carries its width constraint, which skews
                // the column widths; pass nothing when the system key is not shown.
                globe: needsInputModeSwitchKey ? nextKeyboardButton : nil,
                emoji: emojiButton,
                selectPinyin: selectPinyinButton,
                space: spaceButton
            ),
            spacing: keyHorizontalSpacing,
            rowHeight: keyboardChromeRowHeight
        )
    }

    /// Chinese nine-key numbers page. Five equal columns: left 1 + middle 3 + right 1.
    /// Right column width is one quarter of the left zone, matching the letter pad.
    /// Rows are equal height and use only `keySpacing` (no `keyboardGroupSpacing`).
    func makeT9NumbersChrome() -> [UIView] {
        func padButton(_ key: T9NumberPadLayout.Key) -> KeyboardKeyButton {
            if case .delete = key.tap {
                guard let button = makeDeleteButton() as? KeyboardKeyButton else {
                    preconditionFailure("delete button must be a KeyboardKeyButton")
                }
                return button
            }
            let selector: Selector
            var identifier: String?
            let title: String
            switch key.tap {
            case .literal(let text):
                selector = #selector(insertT9NumberPadLiteral(_:))
                identifier = text
                title = text == " " ? spaceButtonTitle : key.title
            case .symbolsPage:
                selector = #selector(switchToSymbolsPage(_:))
                title = key.title
            case .lettersPage:
                selector = #selector(switchToLettersPage(_:))
                title = key.title
            case .delete:
                selector = #selector(deleteKeyTouchUpInside(_:forEvent:))
                title = ""
            case .insertReturn:
                selector = #selector(insertReturn(_:))
                title = ""
            }
            guard let button = makeKeyButton(title: title, action: selector) as? KeyboardKeyButton else {
                preconditionFailure("key button must be a KeyboardKeyButton")
            }
            if let identifier {
                button.accessibilityIdentifier = identifier
            }
            switch key.tap {
            case .literal(" "):
                applyKeyStyle(.space, to: button)
                if key.installsSpaceCursorLongPress {
                    let press = UILongPressGestureRecognizer(
                        target: self, action: #selector(handleSpaceCursorLongPress(_:)))
                    button.addGestureRecognizer(press)
                }
            case .insertReturn:
                applyKeyStyle(.returnKey, to: button)
                returnButton = button
                updateReturnKeyAppearance()
                preferredRowHeightConstraint(for: button, rows: 2, extraHeight: keySpacing).isActive = true
            case .symbolsPage, .lettersPage, .literal("@"), .literal("+"), .literal("-"):
                applyKeyStyle(.function, to: button)
            default:
                break
            }
            return button
        }

        let leftKeys = T9NumberPadLayout.columns[0].map { row -> [KeyboardKeyButton] in
            let buttons = row.map { padButton($0) }
            for button in buttons where button !== returnButton {
                preferredRowHeightConstraint(for: button).isActive = true
            }
            return buttons
        }
        let leftStack = UIStackView(arrangedSubviews: leftKeys.map { $0[0] })
        leftStack.axis = .vertical
        leftStack.spacing = keySpacing
        leftStack.distribution = .fill

        var middleRows: [[KeyboardKeyButton]] = []
        let midStack = UIStackView()
        midStack.axis = .vertical
        midStack.spacing = keySpacing
        midStack.distribution = .fill
        for rowKeys in T9NumberPadLayout.columns[1] {
            let buttons = rowKeys.map { padButton($0) }
            let row = UIStackView(arrangedSubviews: buttons)
            row.axis = .horizontal
            row.spacing = keyHorizontalSpacing
            row.distribution = .fillEqually
            preferredRowHeightConstraint(for: row).isActive = true
            midStack.addArrangedSubview(row)
            middleRows.append(buttons)
        }

        let rightKeys = T9NumberPadLayout.columns[2].map { row -> [KeyboardKeyButton] in
            row.map { padButton($0) }
        }
        for button in rightKeys.flatMap({ $0 }) where button !== returnButton {
            preferredRowHeightConstraint(for: button).isActive = true
        }
        let rightStack = UIStackView(arrangedSubviews: rightKeys.map { $0[0] })
        rightStack.axis = .vertical
        rightStack.spacing = keySpacing
        rightStack.distribution = .fill

        let leftZone = UIStackView(arrangedSubviews: [leftStack, midStack])
        leftZone.axis = .horizontal
        leftZone.spacing = keyHorizontalSpacing
        leftZone.distribution = .fill
        leftZone.alignment = .fill

        let host = T9NineKeyChromeHost(arrangedSubviews: [leftZone, rightStack])
        host.axis = .horizontal
        host.spacing = keyHorizontalSpacing
        host.distribution = .fill
        host.alignment = .fill
        rightStack.setContentHuggingPriority(.required, for: .horizontal)
        rightStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            midStack.widthAnchor.constraint(equalTo: leftStack.widthAnchor, multiplier: 3),
            rightStack.widthAnchor.constraint(equalTo: leftZone.widthAnchor, multiplier: 0.25),
        ])
        host.configureTouchColumns([
            .init(container: leftStack, rows: leftKeys),
            .init(container: midStack, rows: middleRows),
            .init(container: rightStack, rows: rightKeys),
        ])
        preferredRowHeightConstraint(for: host, rows: 4, extraHeight: keySpacing * 3).isActive = true
        return [host]
    }

    // MARK: === 字母行 ===

    /// 构建一排字母键按钮。
    /// - Parameters:
    ///   - keys: 按键标题数组（小写形式，displayTitle(for:) 会根据 Shift 状态转换）
    ///   - horizontalInset: 水平内缩距离（第二行使用 18pt 模拟原生键盘的错位布局）
    /// - Returns: 包含字母键的水平 UIStackView
    func makeLetterRow(_ keys: [String], horizontalInset: CGFloat = 0) -> UIStackView {
        let layout = KeyboardKeyFace.letterLayout(chinese: controller.state.inputMode == .chinese)
        var buttons: [UIView] = []
        for key in keys {
            let face = KeyboardKeyFace.letter(key, layout: layout)
            let button = makeKeyButton(
                title: face.title,
                action: #selector(insertKey(_:))
            )
            KeyboardKeyFaceApplier.apply(
                face, to: button, metrics: keyboardKeyMetrics, traits: traitCollection,
                keyStyle: characterKeyStyle, shifted: isShiftActive)
            (button as? KeyboardKeyButton)?.isOrdinaryRolloverParticipant = true
            button.accessibilityIdentifier = key
            letterButtons.append(button)
            applyShuangpinSublegend(to: button, key: key)

            if KeyPopupView.hasVariants(for: key) {
                let longPress = UILongPressGestureRecognizer(
                    target: self,
                    action: #selector(handleKeyLongPress(_:))
                )
                longPress.minimumPressDuration = 0.3
                longPress.delegate = ordinaryLongPressDelegate
                button.addGestureRecognizer(longPress)
                if let keyButton = button as? KeyboardKeyButton {
                    keyButton.supportsOrdinaryLongPressVariants = true
                    keyButton.ordinaryLongPressTarget = self
                    keyButton.ordinaryLongPressAction = #selector(handleKeyLongPress(_:))
                    keyButton.ordinaryLongPressDelegate = ordinaryLongPressDelegate
                }
            }

            buttons.append(button)
        }

        let row = KeyboardSurfaceComposer.makeEqualWidthRow(
            buttons, spacing: keyHorizontalSpacing, horizontalInset: horizontalInset)
        preferredRowHeightConstraint(for: row).isActive = true
        return row
    }

    // MARK: === 文本行（数字/符号）===

    func makeTextRow(_ keys: [String], actionOverrides: [String: Selector] = [:]) -> UIStackView {
        var buttons: [UIView] = []
        for key in keys {
            let action = actionOverrides[key] ?? #selector(insertKey(_:))
            let button = makeKeyButton(title: key, action: action)
            if action == #selector(insertKey(_:)) {
                (button as? KeyboardKeyButton)?.isOrdinaryRolloverParticipant = true
            }
            buttons.append(button)
        }
        let row = KeyboardSurfaceComposer.makeEqualWidthRow(buttons, spacing: keyHorizontalSpacing)
        preferredRowHeightConstraint(for: row).isActive = true
        return row
    }

    /// 中文数字页第三行：左侧进入符号页，右侧删除，中间保留常用中文标点。
    ///
    /// 结构对应字母页第三行的功能键 + 字符区 + 删除键，而不是普通等宽文本行。
    func makeChineseNumbersThirdRow() -> UIStackView {
        let symbolPageButton = makeKeyButton(
            title: "#+=",
            action: #selector(toggleKeyboardPage(_:))
        )
        let punctuationRow = makeTextRow(["。", "，", "、", "？", "！", "."])
        let deleteButton = makeDeleteButton()
        applyKeyStyle(.function, to: symbolPageButton)
        let row = KeyboardSurfaceComposer.makeWeightedRow(
            [
                KeyboardWeightedSlot(symbolPageButton, width: primaryFunctionKeyWidth),
                KeyboardWeightedSlot(punctuationRow),
                KeyboardWeightedSlot(deleteButton, width: primaryFunctionKeyWidth),
            ],
            spacing: thirdRowFunctionSpacing
        )
        preferredRowHeightConstraint(for: row).isActive = true
        return row
    }

    /// 英文数字页第三行：左侧进入二级符号页，右侧删除，中间是英文常用标点。
    func makeEnglishNumbersThirdRow() -> UIStackView {
        makeFunctionWrappedTextRow(
            leadingTitle: "#+=",
            leadingAction: #selector(toggleKeyboardPage(_:)),
            textKeys: [".", ",", "?", "!", "’"]
        )
    }

    /// 英文二级符号页第三行：左侧回到 123 页，右侧删除，中间复用英文常用标点。
    func makeEnglishSymbolsThirdRow() -> UIStackView {
        makeFunctionWrappedTextRow(
            leadingTitle: "123",
            leadingAction: #selector(switchToNumbersPage(_:)),
            textKeys: [".", ",", "?", "!", "’"]
        )
    }

    /// 构建「左功能键 + 等宽字符区 + 删除键」的第三行。
    private func makeFunctionWrappedTextRow(
        leadingTitle: String,
        leadingAction: Selector,
        textKeys: [String]
    ) -> UIStackView {
        let leadingButton = makeKeyButton(title: leadingTitle, action: leadingAction)
        let textRow = makeTextRow(textKeys)
        let deleteButton = makeDeleteButton()
        applyKeyStyle(.function, to: leadingButton)
        let row = KeyboardSurfaceComposer.makeWeightedRow(
            [
                KeyboardWeightedSlot(leadingButton, width: primaryFunctionKeyWidth),
                KeyboardWeightedSlot(textRow),
                KeyboardWeightedSlot(deleteButton, width: primaryFunctionKeyWidth),
            ],
            spacing: thirdRowFunctionSpacing
        )
        preferredRowHeightConstraint(for: row).isActive = true
        return row
    }

    /// 中文二级符号页第三行：左侧回到 123 页，右侧删除，中间是常用标点。
    func makeChineseSymbolsThirdRow() -> UIStackView {
        let numbersPageButton = makeKeyButton(
            title: "123",
            action: #selector(switchToNumbersPage(_:))
        )
        let punctuationRow = makeChineseSymbolsPunctuationRow()
        let deleteButton = makeDeleteButton()
        applyKeyStyle(.function, to: numbersPageButton)
        let row = KeyboardSurfaceComposer.makeWeightedRow(
            [
                KeyboardWeightedSlot(numbersPageButton, width: primaryFunctionKeyWidth),
                KeyboardWeightedSlot(punctuationRow),
                KeyboardWeightedSlot(deleteButton, width: primaryFunctionKeyWidth),
            ],
            spacing: thirdRowFunctionSpacing
        )
        preferredRowHeightConstraint(for: row).isActive = true
        return row
    }

    /// 中文二级符号页中间字符区。`^_^` 与九键共用 `.pressKaomoji`。
    private func makeChineseSymbolsPunctuationRow() -> UIStackView {
        var buttons: [UIView] = []
        for key in ["…", "，", KaomojiChrome.keyTitle, "？", "！", "‘"] {
            let action: Selector =
                key == KaomojiChrome.keyTitle
                ? #selector(insertKaomoji(_:))
                : #selector(insertKey(_:))
            let button = makeKeyButton(title: key, action: action)
            if action == #selector(insertKey(_:)) {
                (button as? KeyboardKeyButton)?.isOrdinaryRolloverParticipant = true
            }
            buttons.append(button)
        }
        let row = KeyboardSurfaceComposer.makeEqualWidthRow(buttons, spacing: keyHorizontalSpacing)
        preferredRowHeightConstraint(for: row).isActive = true
        return row
    }

    // MARK: === 第三行（Shift + 字母 + 删除）===

    func makeLetterThirdRow() -> UIStackView {
        shiftButton = makeChromeKeyButton(.shift, action: #selector(toggleShift(_:)))
        let letterRow = makeLetterRow(["z", "x", "c", "v", "b", "n", "m"])
        let deleteButton = makeDeleteButton()
        let row = KeyboardSurfaceComposer.assembleEdgeWrappedRow(
            leading: shiftButton,
            middle: letterRow,
            trailing: deleteButton,
            spacing: thirdRowFunctionSpacing,
            edgeWidth: primaryFunctionKeyWidth,
            rowHeight: keyboardChromeRowHeight
        )
        updateShiftButtonAppearance()
        return row
    }
}

extension KeyboardViewController {
    func keyboardChromeRowHeight(_ view: UIView, _ rows: CGFloat, _ extraHeight: CGFloat) -> NSLayoutConstraint {
        preferredRowHeightConstraint(for: view, rows: rows, extraHeight: extraHeight)
    }
}
