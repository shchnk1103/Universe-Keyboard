import KeyboardCore
import SwiftUI

/// Subpage A. 高度调节由键盘扩展内的单表面直接触摸完成：
/// 页面只保留标记输入宿主与说明文案，不再挂窗口层的重复虚线 / 把手指示器。
struct KeyboardHeightSettingsView: View {
    var anchor: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var previewSession = KeyboardHeightAdjustmentPageSession()
    @State private var exitMonitor = KeyboardHeightPageExitMonitor()
    @State private var hidesTabBar = true
    private var defaults: UserDefaults? { UserDefaults(suiteName: universeAppGroupID) }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppSpacing.section) {
                        Text(KeyboardHeightSettingsCopy.fullAccessExplanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("若未显示 Universe Keyboard，请先在系统设置中启用，再使用地球键切换。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button(KeyboardPreviewCopy.reopenMarker) { previewSession.reopen() }
                    }
                    .padding(AppSpacing.screen)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id("appearance.height")
                }
                KeyboardHeightInputHost(session: previewSession)
                    .frame(width: 1, height: 1)
            }
            .onAppear {
                if anchor == "appearance.height" {
                    proxy.scrollTo("appearance.height", anchor: .bottom)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .onAppear {
            hidesTabBar = true
            previewSession.beginIfNeeded()
            exitMonitor.onDismiss = leavePageAfterKeyboardAction
            exitMonitor.start()
        }
        .navigationTitle(KeyboardPreviewCopy.heightTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(hidesTabBar ? .hidden : .visible, for: .tabBar)
        .onDisappear {
            previewSession.end()
            exitMonitor.stop()
            defaults?.removeObject(forKey: KeyboardPreviewNotification.heightKey)
            hidesTabBar = false
        }
    }

    /// 取消 / 确认都由键盘里的按钮结束会话：收起键盘并回到上一页。
    private func leavePageAfterKeyboardAction() {
        previewSession.end()
        dismiss()
    }
}
