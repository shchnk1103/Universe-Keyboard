import KeyboardCore
import KeyboardPreviewUI
import SwiftUI
import UIKit

/// Subpage A. A non-interactive four-row keyboard sits on the bottom safe area.
/// Only the top hit strip drags, and only `confirm` / `reset` touch the App Group.
struct KeyboardHeightSettingsView: View {
    var anchor: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var sceneHeight: Double = 0
    @State private var sceneWidth: Double = 0
    @State private var draft = KeyboardAppearanceHeightDraft()
    @State private var previewSession = KeyboardHeightAdjustmentPageSession()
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
                }
                preview
                    .id("appearance.height")
                KeyboardHeightInputHost(session: previewSession)
                    .frame(width: 1, height: 1)
            }
            // 拖动时在目标键盘顶边画一条 120Hz 虚线，抬手消失。
            .overlay(alignment: .bottom) {
                if draft.isDragging {
                    Rectangle()
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                        .frame(height: 1)
                        .padding(.bottom, draft.previewHeight)
                        .allowsHitTesting(false)
                }
            }
            .onAppear {
                if anchor == "appearance.height" {
                    proxy.scrollTo("appearance.height", anchor: .bottom)
                }
            }
        }
        .background(SceneMetricsReader(height: $sceneHeight, width: $sceneWidth).frame(width: 0, height: 0))
        .background(Color(.systemGroupedBackground))
        .onAppear {
            hidesTabBar = true
            draft.lockWidth(screenWidth: CGFloat(sceneWidth))
            draft.adoptScene(sceneHeight: sceneHeight, defaults: defaults)
            previewSession.beginIfNeeded()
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
            defaults?.removeObject(forKey: KeyboardPreviewNotification.heightKey)
            hidesTabBar = false
        }
    }

    /// 顶部拖条：只负责改草稿并在拖动/抬手时把目标行高同步给真实键盘。
    private var preview: some View {
        KeyboardHeightDragHitStrip(draft: $draft, sceneHeight: sceneHeight, onCommit: sendHeightPreview)
            .background(Color(.secondarySystemBackground))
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

/// The only draggable region. Horizontal movement is ignored. Dragging does not write.
private struct KeyboardHeightDragHitStrip: View {
    /// 拖动中的实时预览节流间隔；比 120Hz 手势回调慢，避免每帧跨进程通知。
    private static let previewThrottle: TimeInterval = 0.1

    @Binding var draft: KeyboardAppearanceHeightDraft
    var sceneHeight: Double
    var onCommit: () -> Void
    @State private var lastSentAt = Date.distantPast

    var body: some View {
        Capsule()
            .fill(Color.secondary)
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: KeyboardAppearanceHeightDraft.minimumHitStripHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        draft.beginDrag()
                        draft.updateDrag(translation: value.translation, sceneHeight: sceneHeight)
                        // 拖动中节流通知真实键盘；抬手时再无条件同步一次终值。
                        let now = Date()
                        if now.timeIntervalSince(lastSentAt) >= Self.previewThrottle {
                            lastSentAt = now
                            onCommit()
                        }
                    }
                    .onEnded { _ in
                        draft.endDrag(sceneHeight: sceneHeight)
                        lastSentAt = .distantPast
                        onCommit()
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(KeyboardPreviewCopy.heightTitle)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    announce(draft.adjust(increased: true, sceneHeight: sceneHeight))
                    onCommit()
                case .decrement:
                    announce(draft.adjust(increased: false, sceneHeight: sceneHeight))
                    onCommit()
                @unknown default:
                    return
                }
            }
    }

    private func announce(_ message: String) {
        UIAccessibility.post(notification: .announcement, argument: message)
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
