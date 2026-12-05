import UIKit

/// Local presentation parameters for the compact keyboard header, not input state.
public enum KeyboardDesignTokens {
    public enum CandidateBar {
        static public let totalHeight: CGFloat = 46
        static public var normalCellHeight: CGFloat { totalHeight }
        static public let actionZoneWidth: CGFloat = 56
        static public let actionSymbolSize: CGFloat = 22
        static public let minimumTouchSize: CGFloat = 44
        /// Idle quick-menu wordmark (`KB-QUICKMENU-REDESIGN-001`). Width is the
        /// measured text plus horizontal padding, not a fixed 56pt badge.
        static public let wordmarkText = "Universe"
        static public let wordmarkPointSize: CGFloat = 16
        static public let wordmarkCompactPointSize: CGFloat = 14
        static public let wordmarkHorizontalPadding: CGFloat = 10
        /// Neutral tracking inside the approved 0...-0.2pt range.
        static public let wordmarkTracking: CGFloat = -0.1
        static public let horizontalPadding: CGFloat = 6
        static public let trailingContentPadding: CGFloat = 8
        /// Physical-pixel count for the compact-bar action separator. The view
        /// divides this by `max(traitCollection.displayScale, 1)` at runtime.
        static public let actionSeparatorPixelWidth: CGFloat = 1
        static public let actionSeparatorHeightRatio: CGFloat = 0.6
    }

    public enum ExpandedCandidates {
        static public let rowHeight: CGFloat = 42
        // Center the shorter first row on the compact row's text baseline.
        static public let contentInsets = UIEdgeInsets(
            top: (CandidateBar.normalCellHeight - rowHeight) / 2,
            left: CandidateBar.horizontalPadding, bottom: 6, right: CandidateBar.trailingContentPadding)
        static public let itemSpacing: CGFloat = 0
        static public let minimumReadableExtent: CGFloat = 12
        static public let minimumReadableFraction: CGFloat = 0.2
        static public let expandDuration: TimeInterval = 0.18
        static public let collapseDuration: TimeInterval = 0.16
    }

    public enum T9PinyinBar {
        static public let visibleHeight: CGFloat = 34
    }

    public enum CandidateActionAppearance {
        static public var symbolColor: UIColor { .secondaryLabel }

        static public var backgroundColor: UIColor {
            UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 30 / 255, green: 30 / 255, blue: 32 / 255, alpha: 1)
                    : UIColor(red: 209 / 255, green: 209 / 255, blue: 214 / 255, alpha: 1)
            }
        }
    }

    /// Quick-menu grid (`KB-QUICKMENU-REDESIGN-001`). Tile fills mirror the
    /// keyboard key palette so the panel can paint without the controller.
    public enum QuickMenu {
        static public let outerMargin: CGFloat = 8
        static public let gridSpacing: CGFloat = 6
        static public let tileCornerRadius: CGFloat = 14
        static public let minimumHitSize: CGFloat = 44
        static public let headerHeight: CGFloat = 44
        static public let columnCount = 4
        static public let rowCount = 2
        static public let openSettingsIdentifier = "quickMenu.openAppSettings"
        static public let manualInstructionIdentifier = "quickMenu.manualOpenInstruction"

        static public var minimumContentWidth: CGFloat {
            CGFloat(columnCount) * minimumHitSize + outerMargin * 2 + gridSpacing * CGFloat(columnCount - 1)
        }

        /// Grid-only minimum: outer margins, two hit rows, and one inter-row gap.
        /// The header sits outside this height.
        static public var minimumGridHeight: CGFloat {
            outerMargin * 2 + minimumHitSize * 2 + gridSpacing
        }

        static public var surfaceColor: UIColor { CandidateActionAppearance.backgroundColor }

        static public var tileFill: UIColor {
            UIColor { traits in
                guard traits.userInterfaceStyle == .dark else { return .white }
                return UIColor(red: 62 / 255, green: 62 / 255, blue: 64 / 255, alpha: 1)
            }
        }

        static public var tileSelectedFill: UIColor {
            UIColor { traits in
                guard traits.userInterfaceStyle == .dark else {
                    return UIColor(red: 235 / 255, green: 235 / 255, blue: 237 / 255, alpha: 1)
                }
                return UIColor(red: 92 / 255, green: 92 / 255, blue: 96 / 255, alpha: 1)
            }
        }
    }
}
