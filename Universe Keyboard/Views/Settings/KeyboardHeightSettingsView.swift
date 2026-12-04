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
                        NavigationLink(KeyboardPreviewCopy.reopenMarker) {
                            KeyboardHeightMarkerSessionView()
                        }
                    }
                    .padding(AppSpacing.screen)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                preview
                    .id("appearance.height")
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
        .onDisappear { hidesTabBar = false }
    }

    private var preview: some View {
        let rowHeight = max(0, (draft.previewHeight - KeyboardAppearanceHeightDraft.chromeHeight) / 4)
        let width = draft.previewWidth > 0
            ? draft.previewWidth
            : KeyboardAppearanceHeightDraft.previewWidth(screenWidth: CGFloat(sceneWidth))
        return VStack(spacing: 0) {
            KeyboardHeightDragHitStrip(draft: $draft, sceneHeight: sceneHeight)
            ZStack(alignment: .bottom) {
                VStack(spacing: 6) {
                    ForEach(Array(KeyboardPreviewCatalog.heightRows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 4) {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, title in
                                Text(title)
                                    .font(.system(size: 16, weight: .regular))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.5)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(Color(.systemBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(height: rowHeight)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .accessibilityHidden(true)

                HStack(spacing: 8) {
                    AppActionButton(title: KeyboardPreviewCopy.reset, systemImage: "arrow.counterclockwise", prominence: .secondary) {
                        draft.reset(defaults: defaults)
                    }
                    AppActionButton(title: KeyboardPreviewCopy.cancel, systemImage: "xmark", prominence: .secondary) {
                        draft.cancel()
                        dismiss()
                    }
                    AppActionButton(title: KeyboardPreviewCopy.confirm, systemImage: "checkmark", prominence: .primary) {
                        draft.confirm(sceneHeight: sceneHeight, defaults: defaults)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
        .frame(width: width > 0 ? width : nil, height: draft.previewHeight)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
        .padding(.bottom, AppSpacing.screen)
    }
}

/// The only draggable region. Horizontal movement is ignored. Dragging does not write.
private struct KeyboardHeightDragHitStrip: View {
    @Binding var draft: KeyboardAppearanceHeightDraft
    var sceneHeight: Double

    var body: some View {
        Color.clear
            .frame(height: KeyboardAppearanceHeightDraft.minimumHitStripHeight)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        draft.beginDrag()
                        draft.updateDrag(translation: value.translation, sceneHeight: sceneHeight)
                    }
                    .onEnded { _ in
                        draft.endDrag(sceneHeight: sceneHeight)
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(KeyboardPreviewCopy.heightTitle)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    announce(draft.adjust(increased: true, sceneHeight: sceneHeight))
                case .decrement:
                    announce(draft.adjust(increased: false, sceneHeight: sceneHeight))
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
        view.report = { height = $0; width = $1 }
        return view
    }

    func updateUIView(_ uiView: SceneMetricsView, context: Context) {
        uiView.report = { height = $0; width = $1 }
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
