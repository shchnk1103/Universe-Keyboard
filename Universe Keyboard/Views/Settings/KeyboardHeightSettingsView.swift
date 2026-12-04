import KeyboardCore
import KeyboardPreviewUI
import SwiftUI
import UIKit

/// Subpage A. 页面本身只放说明与固定输入宿主；真正的拖动把手、虚线目标线和键盘
/// 一起活在窗口层：一条指示器、一个 Y、键盘隐藏时同生同灭。
struct KeyboardHeightSettingsView: View {
    var anchor: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var sceneHeight: Double = 0
    @State private var sceneWidth: Double = 0
    @State private var draft = KeyboardAppearanceHeightDraft()
    @State private var previewSession = KeyboardHeightAdjustmentPageSession()
    @State private var keyboard = SystemKeyboardFrameObserver()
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
        .background(SceneMetricsReader(height: $sceneHeight, width: $sceneWidth).frame(width: 0, height: 0))
        .background(indicator)
        .background(Color(.systemGroupedBackground))
        .onAppear {
            hidesTabBar = true
            draft.lockWidth(screenWidth: CGFloat(sceneWidth))
            draft.adoptScene(sceneHeight: sceneHeight, defaults: defaults)
            previewSession.beginIfNeeded()
            keyboard.start()
            exitMonitor.onDismiss = leavePageAfterKeyboardAction
            exitMonitor.start()
        }
        .onChange(of: sceneHeight) { _, newValue in
            guard !draft.isDragging else { return }
            draft.adoptScene(sceneHeight: newValue, defaults: defaults)
        }
        .onChange(of: sceneWidth) { _, newValue in
            draft.lockWidth(screenWidth: CGFloat(newValue))
        }
        .navigationTitle(KeyboardPreviewCopy.heightTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(hidesTabBar ? .hidden : .visible, for: .tabBar)
        .onDisappear {
            previewSession.end()
            exitMonitor.stop()
            keyboard.stop()
            defaults?.removeObject(forKey: KeyboardPreviewNotification.heightKey)
            hidesTabBar = false
        }
    }

    /// 窗口层拖动指示器。拖动阶段只移动指示器本身；抬手才写 App Group 并通知键盘，
    /// 真实键盘因此只跳一次，没有拖动中的抖动。
    private var indicator: some View {
        KeyboardHeightDragIndicator(
            targetHeight: draft.previewHeight,
            keyboardFrame: keyboard.frame,
            onDragChanged: { translation in
                draft.beginDrag()
                draft.updateDrag(translation: CGSize(width: 0, height: translation), sceneHeight: sceneHeight)
            },
            onDragEnded: {
                draft.endDrag(sceneHeight: sceneHeight)
                sendHeightPreview()
            },
            onAccessibilityAdjust: { increased in
                announce(draft.adjust(increased: increased, sceneHeight: sceneHeight))
                sendHeightPreview()
            }
        )
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 取消 / 确认都由键盘里的按钮结束会话：收起键盘并回到上一页。
    private func leavePageAfterKeyboardAction() {
        previewSession.end()
        dismiss()
    }

    private func announce(_ message: String) {
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func sendHeightPreview() {
        guard let defaults,
            let rowHeight = try? KeyboardHeightSettings.rowHeight(
                wellHeight: Double(draft.wellHeight), sceneHeight: sceneHeight)
        else { return }
        defaults.set(rowHeight, forKey: KeyboardPreviewNotification.heightKey)
        KeyboardPreviewNotification.post()
    }
}

private struct SceneMetricsReader: UIViewRepresentable {
    @Binding var height: Double
    @Binding var width: Double

    func makeUIView(context: Context) -> SceneMetricsView {
        let view = SceneMetricsView()
        view.report = {
            height = $0; width = $1
        }
        return view
    }

    func updateUIView(_ uiView: SceneMetricsView, context: Context) {
        uiView.report = {
            height = $0; width = $1
        }
    }

    final class SceneMetricsView: UIView {
        var report: ((Double, Double) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportMetrics()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            reportMetrics()
        }
        private func reportMetrics() {
            guard let scene = window?.windowScene else { return }
            let bounds = scene.coordinateSpace.bounds
            let height = Double(bounds.height)
            let width = Double(bounds.width)
            DispatchQueue.main.async { [weak self] in self?.report?(height, width) }
        }
    }
}
