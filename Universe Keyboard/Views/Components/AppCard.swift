import KeyboardCore
import SwiftUI
import UIKit

/// Grouped secondary-background card used by Home and Settings list chrome.
///
/// Defaults come from `AppRadius` / `AppSpacing` (phase-1 list polish).
struct AppCard<Content: View>: View {
    var horizontalPadding: CGFloat = AppSpacing.card
    var verticalPadding: CGFloat = AppSpacing.cardRowVertical
    var cornerRadius: CGFloat = AppRadius.card
    /// 银色 hairline 描边（PB-015 PR-2）：默认开，可按调用点关闭。
    var silverHairline: Bool = true
    @ViewBuilder var content: () -> Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @State private var increasedContrast = false
    private var seasonal: AppSeasonalState { .shared }

    var body: some View {
        content()
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            // v4：节日开启时卡片换键帽白（深色 #245A43），关闭保持原生分组卡片。
            .background(
                seasonal.isActive
                    ? AppSeasonalToken.color(.cardSurface, scheme: colorScheme)
                    : Color(.secondarySystemGroupedBackground)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if silverHairline {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            AppSilverToken.fillStyle(
                                AppSilverToken.resolved(
                                    .hairline,
                                    reduceTransparency: reduceTransparency,
                                    increaseContrast: increasedContrast)),
                            lineWidth: 0.5)
                }
            }
            .silverIncreasedContrast($increasedContrast)
    }
}

/// Settings-style section: footnote title, content stack, optional caption footer.
struct SettingsGroup<Content: View>: View {
    let title: String
    var footer: String? = nil
    var contentSpacing: CGFloat = AppSpacing.group
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: contentSpacing) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(nil)
                .padding(.horizontal, 4)

            content()

            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
            }
        }
    }
}

/// Leading `AppIconTile` + trailing content row (toggles, sliders, etc.).
struct SettingsIconRow<Content: View>: View {
    let systemImage: String
    var tileSize: CGFloat = AppIconSize.standard
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .center, spacing: AppSpacing.row) {
            AppIconTile(systemImage: systemImage, size: tileSize)
            content()
        }
    }
}
