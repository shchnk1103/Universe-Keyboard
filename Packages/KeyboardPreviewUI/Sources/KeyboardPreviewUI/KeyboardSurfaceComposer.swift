import UIKit

/// The one construction path for a key face, an equal-width row, the candidate bar,
/// and the T9 path bar. Production attaches targets and height tracking afterwards.
/// The settings preview uses the same objects without those callbacks.
@MainActor
public enum KeyboardSurfaceComposer {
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

    public static func makePathBar(
        height: CGFloat, target: AnyObject?, selectAction: Selector
    ) -> T9PinyinPathBarView {
        T9PinyinPathBarView(height: height, target: target, selectAction: selectAction)
    }
}
