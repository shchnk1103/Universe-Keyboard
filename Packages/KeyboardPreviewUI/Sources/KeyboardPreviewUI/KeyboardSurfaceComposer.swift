import UIKit

/// The one construction path for a key face, an equal-width row, the candidate bar,
/// and the T9 path bar. Production attaches targets and height tracking afterwards.
/// The settings preview uses the same objects without those callbacks.
public struct KeyboardWeightedSlot {
    public let view: UIView
    public let width: CGFloat?

    public init(_ view: UIView, width: CGFloat? = nil) {
        self.view = view
        self.width = width
    }
}

@MainActor
public enum KeyboardSurfaceComposer {
    public static let functionKeyWidth: CGFloat = 46
    public static let functionRowSpacing: CGFloat = 10
    public static let returnKeyWidth: CGFloat = 78
    public static let functionSymbolPointSize: CGFloat = 22
    public static func makeKeyButton(
        title: String, characterPointSize: CGFloat, bold: Bool
    ) -> KeyboardKeyButton {
        KeyboardKeyFaceFactory.makeButton(
            title: title, characterPointSize: characterPointSize, bold: bold)
    }

    public static func makeEqualWidthRow(
        _ buttons: [UIView], spacing: CGFloat, horizontalInset: CGFloat = 0
    ) -> UIStackView {
        KeyboardRowGeometry.makeEqualWidthRow(
            buttons, spacing: spacing, horizontalInset: horizontalInset)
    }

    public static func makeCandidateBar(
        backgroundColor: UIColor, interactionTarget: AnyObject?, expandAction: Selector
    ) -> CandidateBarView {
        CandidateBarView(
            backgroundColor: backgroundColor,
            interactionTarget: interactionTarget,
            expandAction: expandAction
        )
    }

    /// Fixed-width function keys plus flexible middle or space. Callers still own row height.
    public static func makeWeightedRow(_ slots: [KeyboardWeightedSlot], spacing: CGFloat) -> UIStackView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = spacing
        row.distribution = .fill
        row.alignment = .fill
        var constraints: [NSLayoutConstraint] = []
        for slot in slots {
            row.addArrangedSubview(slot.view)
            if let width = slot.width {
                constraints.append(slot.view.widthAnchor.constraint(equalToConstant: width))
            }
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    /// Nine-key bottom rhythm: emoji and 选拼音 share one column; space spans two plus the inner gap.
    public static func pinNineKeyBottomWidths(
        globe: UIView?, emoji: UIView, selectPinyin: UIView, space: UIView, spacing: CGFloat
    ) {
        emoji.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        selectPinyin.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        space.setContentHuggingPriority(.defaultLow, for: .horizontal)
        emoji.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        selectPinyin.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        space.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var constraints = [
            emoji.widthAnchor.constraint(equalTo: selectPinyin.widthAnchor),
            space.widthAnchor.constraint(equalTo: emoji.widthAnchor, multiplier: 2, constant: spacing),
        ]
        if let globe {
            constraints.append(globe.widthAnchor.constraint(equalTo: emoji.widthAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    public static func makePathBar(
        height: CGFloat, target: AnyObject?, selectAction: Selector
    ) -> T9PinyinPathBarView {
        T9PinyinPathBarView(height: height, target: target, selectAction: selectAction)
    }

    /// 九键底行已经造好的控件。这里只摆列宽，不添加 target。
    public struct T9BottomControls {
        /// `nil` when the host hides the globe key: a hidden arranged subview still
        /// carries its width constraint, which fights the row's other widths.
        public var globe: UIView?
        public var emoji: UIView
        public var selectPinyin: UIView
        public var space: UIView
        public init(globe: UIView?, emoji: UIView, selectPinyin: UIView, space: UIView) {
            self.globe = globe
            self.emoji = emoji
            self.selectPinyin = selectPinyin
            self.space = space
        }
    }

    /// 九键整面已经造好的控件。字母键和功能键都由调用方注入。
    public struct T9NineKeyControls {
        public var numbers: UIView
        public var punctuation: UIView
        public var abc: UIView
        public var def: UIView
        public var symbols: UIView
        public var ghi: UIView
        public var jkl: UIView
        public var mno: UIView
        public var inputMode: UIView
        public var pqrs: UIView
        public var tuv: UIView
        public var wxyz: UIView
        public var delete: UIView
        public var kaomoji: UIView
        public var returnKey: UIView
        public var bottom: UIStackView
        public init(
            numbers: UIView, punctuation: UIView, abc: UIView, def: UIView,
            symbols: UIView, ghi: UIView, jkl: UIView, mno: UIView,
            inputMode: UIView, pqrs: UIView, tuv: UIView, wxyz: UIView,
            delete: UIView, kaomoji: UIView, returnKey: UIView, bottom: UIStackView
        ) {
            self.numbers = numbers
            self.punctuation = punctuation
            self.abc = abc
            self.def = def
            self.symbols = symbols
            self.ghi = ghi
            self.jkl = jkl
            self.mno = mno
            self.inputMode = inputMode
            self.pqrs = pqrs
            self.tuv = tuv
            self.wxyz = wxyz
            self.delete = delete
            self.kaomoji = kaomoji
            self.returnKey = returnKey
            self.bottom = bottom
        }
    }

    /// 组装结果。生产用这些行登记触摸列；预览只展示 host。
    public struct T9NineKeyLayout {
        public let host: UIStackView
        public let leftStack: UIStackView
        public let rightStack: UIStackView
        public let row1: UIStackView
        public let row2: UIStackView
        public let row3: UIStackView
        public let bottom: UIStackView
    }

    public typealias RowHeight = (_ view: UIView, _ rows: CGFloat, _ extraHeight: CGFloat) -> NSLayoutConstraint

    /// `[地球? | 表情 | 选拼音 | 空格(两列)]`。地球键的显隐由调用方决定。
    public static func assembleT9BottomRow(
        _ controls: T9BottomControls, spacing: CGFloat, rowHeight: RowHeight
    ) -> UIStackView {
        var slots: [KeyboardWeightedSlot] = []
        if let globe = controls.globe {
            slots.append(KeyboardWeightedSlot(globe))
        }
        slots.append(contentsOf: [
            KeyboardWeightedSlot(controls.emoji),
            KeyboardWeightedSlot(controls.selectPinyin),
            KeyboardWeightedSlot(controls.space),
        ])
        let row = makeWeightedRow(slots, spacing: spacing)
        pinNineKeyBottomWidths(
            globe: controls.globe, emoji: controls.emoji, selectPinyin: controls.selectPinyin,
            space: controls.space, spacing: spacing
        )
        rowHeight(row, 1, 0).isActive = true
        return row
    }

    /// 左四列（三行 + 底行）和右列（删除、颜表情、跨两行回车）。`host` 由调用方创建。
    public static func assembleT9NineKeyChrome(
        host: UIStackView,
        controls: T9NineKeyControls,
        horizontalSpacing: CGFloat,
        verticalSpacing: CGFloat,
        groupSpacing: CGFloat,
        rowHeight: RowHeight
    ) -> T9NineKeyLayout {
        func grid(_ views: [UIView]) -> UIStackView {
            let row = makeEqualWidthRow(views, spacing: horizontalSpacing)
            rowHeight(row, 1, 0).isActive = true
            return row
        }
        let row1 = grid([controls.numbers, controls.punctuation, controls.abc, controls.def])
        let row2 = grid([controls.symbols, controls.ghi, controls.jkl, controls.mno])
        let row3 = grid([controls.inputMode, controls.pqrs, controls.tuv, controls.wxyz])
        let leftStack = UIStackView(arrangedSubviews: [row1, row2, row3, controls.bottom])
        leftStack.axis = .vertical
        leftStack.spacing = verticalSpacing
        leftStack.distribution = .fill
        leftStack.setCustomSpacing(groupSpacing, after: row3)

        rowHeight(controls.delete, 1, 0).isActive = true
        rowHeight(controls.kaomoji, 1, 0).isActive = true
        rowHeight(controls.returnKey, 2, groupSpacing).isActive = true
        let rightStack = UIStackView(arrangedSubviews: [controls.delete, controls.kaomoji, controls.returnKey])
        rightStack.axis = .vertical
        rightStack.spacing = verticalSpacing
        rightStack.distribution = .fill
        rightStack.setCustomSpacing(verticalSpacing, after: controls.kaomoji)

        // The bottom row's emoji key shares a column with `中` above it. Bind it to
        // the grid's first column so both hosts land on the same width, whether or
        // not the globe key is present in the bottom row.
        let bottomViews = controls.bottom.arrangedSubviews
        let emojiIndex = bottomViews.count == 4 ? 1 : 0
        if bottomViews.indices.contains(emojiIndex), let gridFirst = row3.arrangedSubviews.first {
            bottomViews[emojiIndex].widthAnchor.constraint(equalTo: gridFirst.widthAnchor).isActive = true
        }

        host.axis = .horizontal
        host.spacing = horizontalSpacing
        host.distribution = .fill
        host.alignment = .fill
        host.addArrangedSubview(leftStack)
        host.addArrangedSubview(rightStack)
        rightStack.setContentHuggingPriority(.required, for: .horizontal)
        rightStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        rightStack.widthAnchor.constraint(equalTo: leftStack.widthAnchor, multiplier: 0.25).isActive = true
        rowHeight(host, 4, verticalSpacing * 2 + groupSpacing).isActive = true
        // 单元行（左四列 + 右列删除/颜表情）等高，双高回车按同一单元换算。
        // 宿主多给或少给的高度因此在行之间均分，不会整段落到底行；必须在行已进入
        // 同一棵视图树之后再加，否则约束没有共同祖先。
        KeyboardRowGeometry.equalizeRowHeights([
            row1, row2, row3, controls.bottom, controls.delete, controls.kaomoji,
        ])
        NSLayoutConstraint.activate([
            controls.returnKey.heightAnchor.constraint(
                equalTo: row1.heightAnchor, multiplier: 2, constant: groupSpacing)
        ])
        return T9NineKeyLayout(
            host: host, leftStack: leftStack, rightStack: rightStack,
            row1: row1, row2: row2, row3: row3, bottom: controls.bottom
        )
    }

    /// 左功能键 + 中间区域 + 右功能键。26 键第三行走这里。
    public static func assembleEdgeWrappedRow(
        leading: UIView, middle: UIView, trailing: UIView,
        spacing: CGFloat, edgeWidth: CGFloat, rowHeight: RowHeight
    ) -> UIStackView {
        let row = makeWeightedRow(
            [
                KeyboardWeightedSlot(leading, width: edgeWidth),
                KeyboardWeightedSlot(middle),
                KeyboardWeightedSlot(trailing, width: edgeWidth),
            ],
            spacing: spacing
        )
        rowHeight(row, 1, 0).isActive = true
        return row
    }

    /// 26 键底行。尾槽和删除键由调用方决定有没有。
    public static func assembleBottomRow(
        globe: UIView?, pageSwitch: UIView, leading: UIView, space: UIView,
        trailing: (view: UIView, width: CGFloat)?, delete: UIView?, returnKey: UIView,
        spacing: CGFloat, functionWidth: CGFloat, rowHeight: RowHeight
    ) -> UIStackView {
        var slots = [KeyboardWeightedSlot]()
        if let globe {
            slots.append(KeyboardWeightedSlot(globe, width: functionWidth))
        }
        slots.append(contentsOf: [
            KeyboardWeightedSlot(pageSwitch, width: functionWidth),
            KeyboardWeightedSlot(leading, width: functionWidth),
            KeyboardWeightedSlot(space),
        ])
        if let trailing {
            slots.append(KeyboardWeightedSlot(trailing.view, width: trailing.width))
        }
        if let delete {
            slots.append(KeyboardWeightedSlot(delete, width: functionWidth))
        }
        slots.append(KeyboardWeightedSlot(returnKey, width: returnKeyWidth))
        let row = makeWeightedRow(slots, spacing: spacing)
        rowHeight(row, 1, 0).isActive = true
        return row
    }

    /// 把四行装进父栈，第三行后用组间距。
    public static func installTwentySixLetterPage(
        into root: UIStackView, top: UIView, middle: UIView, third: UIView, bottom: UIView, groupSpacing: CGFloat
    ) {
        root.addArrangedSubview(top)
        root.addArrangedSubview(middle)
        root.addArrangedSubview(third)
        root.setCustomSpacing(groupSpacing, after: third)
        root.addArrangedSubview(bottom)
        // 四行同一行高：容器给的高度与行约束不一致时，缺口四行均摊，不只压底行。
        KeyboardRowGeometry.equalizeRowHeights([top, middle, third, bottom])
    }
}
