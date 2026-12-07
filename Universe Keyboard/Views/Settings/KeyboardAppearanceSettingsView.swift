import SwiftUI

/// Two-row hub. The height well and the font / key controls live on the subpages.
/// This page does not hide the tab bar.
struct KeyboardAppearanceSettingsView: View {
    var body: some View {
        ScrollView {
            AppCard(verticalPadding: 0) {
                VStack(spacing: 0) {
                    SettingsNavigationLink(
                        systemImage: "arrow.up.and.down",
                        title: KeyboardPreviewCopy.heightTitle,
                        subtitle: String(localized: "在预览键盘上拖动，确认后保存")
                    ) {
                        KeyboardHeightSettingsView()
                    }
                    hubDivider
                    SettingsNavigationLink(
                        systemImage: "textformat.size",
                        title: KeyboardPreviewCopy.styleTitle,
                        subtitle: String(localized: "候选字、字号、加粗与键面")
                    ) {
                        CandidateAndKeyStyleSettingsView()
                    }
                }
            }
            .padding(AppSpacing.screen)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(KeyboardPreviewCopy.hubTitle)
    }

    private var hubDivider: some View {
        Rectangle()
            .fill(
                AppSilverToken.fillStyle(
                    AppSilverToken.resolved(.hairline, reduceTransparency: false, increaseContrast: false))
            )
            .frame(height: 0.5)
    }
}
