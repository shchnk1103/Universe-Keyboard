import KeyboardCore
import UIKit

/// One height ledger for a keyboard surface.
///
/// The extension turns a row height into the total height it asks the host for; the
/// settings preview turns the frame it was given back into a row height. Both use the
/// same fixed chrome here, so a preview can no longer hand the rows more (or fewer)
/// points than the row-height constraint asks for — slack used to land on the last row.
///
/// Layout this budget describes (matches `KeyboardViewController.setupRootStack`):
///
/// ```
/// contentTopInset           2
/// path bar                  34   (Chinese nine-key only)
/// candidate bar             46
/// row 1                     rowHeight
/// verticalSpacing           8
/// row 2                     rowHeight
/// verticalSpacing           8
/// row 3                     rowHeight
/// groupSpacing              10
/// row 4                     rowHeight
/// contentBottomInset        0
/// ```
public enum KeyboardSurfaceBudget {
    public static let contentTopInset: CGFloat = 2
    public static let contentBottomInset: CGFloat = 0
    public static let rowCount = 4
    /// 26 键与九键共用的行间距。生产与预览都从这里取。
    public static let verticalSpacing: CGFloat = 8
    public static let groupSpacing: CGFloat = 10
    public static var candidateBarHeight: CGFloat { KeyboardDesignTokens.CandidateBar.totalHeight }
    public static var pathBarHeight: CGFloat { KeyboardDesignTokens.T9PinyinBar.visibleHeight }

    /// Everything that is not a row. The gap between the third and fourth row uses
    /// `groupSpacing`, so the `rows - 1` gaps are not all the same width.
    public static func chromeHeight(
        rows: Int = KeyboardSurfaceBudget.rowCount,
        verticalSpacing: CGFloat = KeyboardSurfaceBudget.verticalSpacing,
        groupSpacing: CGFloat = KeyboardSurfaceBudget.groupSpacing,
        includesPathBar: Bool
    ) -> CGFloat {
        let ordinaryGaps = CGFloat(max(0, rows - 2)) * verticalSpacing
        let groupedGap = rows >= 2 ? groupSpacing : 0
        return contentTopInset + candidateBarHeight + contentBottomInset
            + ordinaryGaps + groupedGap + (includesPathBar ? pathBarHeight : 0)
    }

    /// 26 键（无路径条）= 74 + 4×行高；九键（有路径条）= 108 + 4×行高。
    public static func surfaceHeight(
        rowHeight: CGFloat,
        rows: Int = KeyboardSurfaceBudget.rowCount,
        verticalSpacing: CGFloat = KeyboardSurfaceBudget.verticalSpacing,
        groupSpacing: CGFloat = KeyboardSurfaceBudget.groupSpacing,
        includesPathBar: Bool
    ) -> CGFloat {
        rowHeight * CGFloat(rows)
            + chromeHeight(
                rows: rows, verticalSpacing: verticalSpacing, groupSpacing: groupSpacing,
                includesPathBar: includesPathBar)
    }

    /// Inverse of `surfaceHeight`. Nil when the frame cannot carry the rows.
    public static func rowHeight(
        surfaceHeight: CGFloat,
        rows: Int = KeyboardSurfaceBudget.rowCount,
        verticalSpacing: CGFloat = KeyboardSurfaceBudget.verticalSpacing,
        groupSpacing: CGFloat = KeyboardSurfaceBudget.groupSpacing,
        includesPathBar: Bool
    ) -> CGFloat? {
        guard surfaceHeight.isFinite, rows > 0 else { return nil }
        let chrome = chromeHeight(
            rows: rows, verticalSpacing: verticalSpacing, groupSpacing: groupSpacing,
            includesPathBar: includesPathBar)
        let rowHeight = (surfaceHeight - chrome) / CGFloat(rows)
        return rowHeight.isFinite && rowHeight > 0 ? rowHeight : nil
    }
}
