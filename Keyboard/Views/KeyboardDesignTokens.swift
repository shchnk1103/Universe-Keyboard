import UIKit

/// Local presentation parameters for the compact keyboard header, not input state.
enum KeyboardDesignTokens {
    enum CandidateBar {
        static let totalHeight: CGFloat = 46
        static var normalCellHeight: CGFloat { totalHeight }
        static let actionZoneWidth: CGFloat = 56
        static let actionSymbolSize: CGFloat = 22
        static let minimumTouchSize: CGFloat = 44
        /// PB-016-UK-ENTRY-IDLE-AND-LOGO-FIX-001: leading UK quick-menu brand
        /// badge slot. Idle-only visibility means it never crowds candidates,
        /// so the slot widens past the 44pt touch minimum for the mark +
        /// wordmark composition.
        static let ukQuickMenuEntryWidth: CGFloat = 56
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
}
