import UIKit

/// Compact-candidate measurement shared by the live data source and the preview.
public enum CandidateBarItemSizing {
    /// 视觉间距并入 cell 尺寸；layout spacing 保持为 0，避免候选之间出现真实触控空洞。
    public static let visualHorizontalGap: CGFloat = 4
    public static let minimumTouchWidth: CGFloat = 44
    public static let correctionHintSpacing: CGFloat = 3

    public static func size(
        title: String,
        correctionHint: String?,
        preferred: Bool,
        expanded: Bool,
        font: UIFont,
        hintFont: UIFont,
        collectionWidth: CGFloat
    ) -> CGSize {
        let itemHeight =
            expanded
            ? KeyboardDesignTokens.ExpandedCandidates.rowHeight
            : KeyboardDesignTokens.CandidateBar.normalCellHeight
        let titleInsets: CGFloat = preferred ? 16 : 24
        let titleWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width + titleInsets)
        let hintWidth: CGFloat
        if let correctionHint {
            hintWidth =
                correctionHintSpacing
                + ceil((correctionHint as NSString).size(withAttributes: [.font: hintFont]).width)
        } else {
            hintWidth = 0
        }
        let naturalWidth = max(minimumTouchWidth, titleWidth + hintWidth)
        if expanded {
            let maxWidth = max(44, collectionWidth - 16)
            return CGSize(
                width: min(maxWidth, naturalWidth + visualHorizontalGap),
                height: itemHeight
            )
        }
        return CGSize(width: naturalWidth + visualHorizontalGap, height: itemHeight)
    }
}
