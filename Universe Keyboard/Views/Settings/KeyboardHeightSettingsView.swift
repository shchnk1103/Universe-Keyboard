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
    @State private var previewSession = KeyboardHeightAdjustmentPageSession()
    @State private var keyboard = SystemKeyboardFrameObserver()
    @State private var actualHeight = KeyboardActualHeightObserver()
    @State private var exitMonitor = KeyboardHeightPageExitMonitor()
    @State private var hidesTabBar = true
    /// 生产拖动管线：草稿 + 提交闸门。
    ///
    /// 拖动中只改草稿（虚线与把手照常跟手），App Group 一个字节都不写、
    /// Darwin 通知一个都不发；抬手才提交一次。
    @State private var pipeline = KeyboardHeightPreviewPipeline()
    private var defaults: UserDefaults? { UserDefaults(suiteName: universeAppGroupID) }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppSpacing.section) {
                        Text(KeyboardHeightSettingsCopy.fullAccessExplanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(String(localized: "若未显示 Universe Keyboard，请先在系统设置中启用，再使用地球键切换。"))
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
            pipeline.sceneHeight = sceneHeight
            pipeline.draft.lockWidth(screenWidth: CGFloat(sceneWidth))
            pipeline.draft.adoptScene(sceneHeight: sceneHeight, defaults: defaults)
            previewSession.beginIfNeeded()
            keyboard.start()
            actualHeight.start()
            exitMonitor.onDismiss = leavePageAfterKeyboardAction
            exitMonitor.start()
        }
        .onChange(of: sceneHeight) { _, newValue in
            pipeline.sceneHeight = newValue
            guard !pipeline.draft.isDragging else { return }
            pipeline.draft.adoptScene(sceneHeight: newValue, defaults: defaults)
        }
        .onChange(of: sceneWidth) { _, newValue in
            pipeline.draft.lockWidth(screenWidth: CGFloat(newValue))
        }
        // 键盘自报的真实高度：键盘里的重置等改动不会走系统键盘 frame 通知，
        // 只有这条通道能让虚线/手柄跟着回到新的键盘顶。
        //
        // 重置后必须同步“上一次发出去的行高”：页面还记着 46 而键盘已经回到 45 时，
        // 下一次拖回 46 会被当成没变而跳过提交，键盘就永远停在 45。
        .onChange(of: actualHeight.report) { _, newValue in
            guard let newValue else { return }
            KeyboardHeightGuideDiagnostics.trace(
                "report row=\(newValue.rowHeight)"
                    + " total=\(KeyboardHeightGuideDiagnostics.format(newValue.totalHeight))"
                    + " chrome=\(KeyboardHeightGuideDiagnostics.format(newValue.chrome))"
                    + " live=\(self.actualHeight.hasLiveReport)"
                    + " scene=\(KeyboardHeightGuideDiagnostics.format(CGFloat(self.sceneHeight)))"
                    + " derivedTop=\(KeyboardHeightGuideDiagnostics.format(self.reportedKeyboardTop))")
            pipeline.adoptReportedHeight(
                rowHeight: newValue.rowHeight,
                totalHeight: newValue.totalHeight)
        }
        .navigationTitle(KeyboardPreviewCopy.heightTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(hidesTabBar ? .hidden : .visible, for: .tabBar)
        .onDisappear {
            previewSession.end()
            exitMonitor.stop()
            keyboard.stop()
            actualHeight.stop()
            defaults?.removeObject(forKey: KeyboardPreviewNotification.heightKey)
            hidesTabBar = false
        }
    }

    /// 窗口层拖动指示器。拖动中只改草稿里的预览高度：虚线与把手照常跟着手指走，
    /// 但 App Group 一个字节都不写、Darwin 通知一个都不发；抬手才提交一次，
    /// 真实键盘因此只跳一次，没有拖动中的抖动。
    private var indicator: some View {
        KeyboardHeightDragIndicator(
            targetHeight: pipeline.previewHeight,
            keyboardFrame: keyboard.frame,
            keyboardFrameTime: keyboard.lastFrameTime,
            reportedKeyboardTop: reportedKeyboardTop,
            reportedKeyboardTopTime: actualHeight.lastReportTime,
            onDragChanged: { translation in
                pipeline.dragChanged(translationY: translation)
            },
            onDragEnded: {
                pipeline.dragEnded()
            },
            onAccessibilityAdjust: { increased in
                let result = pipeline.accessibilityAdjust(increased: increased)
                announce(result.message)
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

    /// 键盘自报真实高度换算出的键盘上沿（窗口坐标）。
    ///
    /// 键盘里的「重置」不触发系统 `keyboardWillChangeFrame`，系统 frame 会停在旧值；
    /// 用自报的总高算出的上沿才是键盘当下的真实位置，指示器必须以它为准，
    /// 否则重置到更矮的键盘后虚线会被钉在过期的键盘顶边上方。
    private var reportedKeyboardTop: CGFloat? {
        guard let report = actualHeight.report, actualHeight.hasLiveReport,
            report.totalHeight.isFinite, report.totalHeight > 0,
            sceneHeight.isFinite, sceneHeight > 0
        else { return nil }
        let top = sceneHeight - CGFloat(report.totalHeight)
        guard top.isFinite, top > 0 else { return nil }
        return top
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
