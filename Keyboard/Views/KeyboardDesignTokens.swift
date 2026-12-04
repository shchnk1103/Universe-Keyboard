import UIKit

/// Local presentation parameters for the compact keyboard header, not input state.
enum KeyboardDesignTokens {
    enum CandidateBar {
        static let totalHeight: CGFloat = 46
        static var normalCellHeight: CGFloat { totalHeight }
        static let actionZoneWidth: CGFloat = 56
        static let actionSymbolSize: CGFloat = 22
        static let minimumTouchSize: CGFloat = 44
        /// Idle quick-menu wordmark (`KB-QUICKMENU-REDESIGN-001`). Width is the
        /// measured text plus horizontal padding, not a fixed 56pt badge.
        static let wordmarkText = "Universe"
        static let wordmarkPointSize: CGFloat = 16
        static let wordmarkCompactPointSize: CGFloat = 14
        static let wordmarkHorizontalPadding: CGFloat = 10
        /// Neutral tracking inside the approved 0...-0.2pt range.
        static let wordmarkTracking: CGFloat = -0.1
        static let horizontalPadding: CGFloat = 6
        static let trailingContentPadding: CGFloat = 8
        /// Physical-pixel count for the compact-bar action separator. The view
        /// divides this by `max(traitCollection.displayScale, 1)` at runtime.
        static let actionSeparatorPixelWidth: CGFloat = 1
        static let actionSeparatorHeightRatio: CGFloat = 0.6
    }

    enum ExpandedCandidates {
        static let rowHeight: CGFloat = 42
        // Center the shorter first row on the compact row's text baseline.
        static let contentInsets = UIEdgeInsets(
            top: (CandidateBar.normalCellHeight - rowHeight) / 2,
            left: CandidateBar.horizontalPadding, bottom: 6, right: CandidateBar.trailingContentPadding)
        static let itemSpacing: CGFloat = 0
        static let minimumReadableExtent: CGFloat = 12
        static let minimumReadableFraction: CGFloat = 0.2
        static let expandDuration: TimeInterval = 0.18
        static let collapseDuration: TimeInterval = 0.16
    }

    enum T9PinyinBar {
        static let visibleHeight: CGFloat = 34
    }

    enum CandidateActionAppearance {
        static var symbolColor: UIColor { .secondaryLabel }

        static var backgroundColor: UIColor {
            UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 30 / 255, green: 30 / 255, blue: 32 / 255, alpha: 1)
                    : UIColor(red: 209 / 255, green: 209 / 255, blue: 214 / 255, alpha: 1)
            }
        }
    }

    /// Quick-menu grid (`KB-QUICKMENU-REDESIGN-001`). Tile fills mirror the
    /// keyboard key palette so the panel can paint without the controller.
    enum QuickMenu {
        static let outerMargin: CGFloat = 8
        static let gridSpacing: CGFloat = 6
        static let tileCornerRadius: CGFloat = 14
        static let minimumHitSize: CGFloat = 44
        static let headerHeight: CGFloat = 44
        static let columnCount = 4
        static let rowCount = 2
        static let openSettingsIdentifier = "quickMenu.openAppSettings"
        static let manualInstructionIdentifier = "quickMenu.manualOpenInstruction"

        static var minimumContentWidth: CGFloat {
            CGFloat(columnCount) * minimumHitSize + outerMargin * 2 + gridSpacing * CGFloat(columnCount - 1)
        }

        /// Grid-only minimum: outer margins, two hit rows, and one inter-row gap.
        /// The header sits outside this height.
        static var minimumGridHeight: CGFloat {
            outerMargin * 2 + minimumHitSize * 2 + gridSpacing
        }

        static var surfaceColor: UIColor { CandidateActionAppearance.backgroundColor }

        static var tileFill: UIColor {
            UIColor { traits in
                guard traits.userInterfaceStyle == .dark else { return .white }
                return UIColor(red: 62 / 255, green: 62 / 255, blue: 64 / 255, alpha: 1)
            }
        }

        static var tileSelectedFill: UIColor {
            UIColor { traits in
                guard traits.userInterfaceStyle == .dark else {
                    return UIColor(red: 235 / 255, green: 235 / 255, blue: 237 / 255, alpha: 1)
                }
                return UIColor(red: 92 / 255, green: 92 / 255, blue: 96 / 255, alpha: 1)
            }
        }
    }
}
