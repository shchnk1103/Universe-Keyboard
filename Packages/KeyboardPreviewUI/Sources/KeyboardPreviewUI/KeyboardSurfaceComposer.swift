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
        globe: UIView, emoji: UIView, selectPinyin: UIView, space: UIView, spacing: CGFloat
    ) {
        emoji.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        selectPinyin.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        space.setContentHuggingPriority(.defaultLow, for: .horizontal)
        emoji.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        selectPinyin.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        space.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            emoji.widthAnchor.constraint(equalTo: selectPinyin.widthAnchor),
            space.widthAnchor.constraint(equalTo: emoji.widthAnchor, multiplier: 2, constant: spacing),
            globe.widthAnchor.constraint(equalTo: emoji.widthAnchor),
        ])
    }

    public static func makePathBar(
        height: CGFloat, target: AnyObject?, selectAction: Selector
    ) -> T9PinyinPathBarView {
        T9PinyinPathBarView(height: height, target: target, selectAction: selectAction)
    }
}
