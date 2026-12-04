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
    @State private var hidesTabBar = true
    @State private var showingResetSheet = false
    @State private var resetConfirmed = false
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
        .sheet(isPresented: $showingResetSheet, onDismiss: { resetConfirmed = false }) {
            resetSheet
        }
    }

    private var resetSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSpacing.section) {
                Text(KeyboardPreviewCopy.resetSheetTitle)
                    .font(.headline)
                Text(KeyboardPreviewCopy.resetSheetMessage)
                    .font(.body)
                AppActionButton(
                    title: KeyboardPreviewCopy.resetSheetConfirm, systemImage: "arrow.counterclockwise",
                    prominence: .primary, minHeight: 44
                ) {
                    confirmReset()
                }
                .accessibilityIdentifier("keyboardHeight.reset.confirm")
                AppActionButton(
                    title: KeyboardPreviewCopy.cancel, systemImage: "xmark", prominence: .secondary, minHeight: 44
                ) {
                    showingResetSheet = false
                }
                .accessibilityIdentifier("keyboardHeight.reset.cancel")
            }
            .padding(AppSpacing.screen)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .presentationDetents([.height(220), .medium])
        .presentationDragIndicator(.visible)
    }

    private func confirmReset() {
        guard !resetConfirmed else { return }
        let width = CGFloat(sceneWidth)
        if draft.confirmReset(sceneHeight: sceneHeight, sceneWidth: width, defaults: defaults) {
            resetConfirmed = true
            showingResetSheet = false
            UIAccessibility.post(notification: .announcement, argument: KeyboardPreviewCopy.resetSucceeded)
        } else {
            showingResetSheet = false
            UIAccessibility.post(notification: .announcement, argument: KeyboardPreviewCopy.resetUnavailable)
        }
    }

    private var previewSnapshot: KeyboardPreviewSnapshot {
        let rowHeight = max(1, (draft.previewHeight - KeyboardAppearanceHeightDraft.chromeHeight) / 4)
        let style = CharacterKeyStyle(
            size: 17, bold: false, chinese26: .upper, chinese9: .upper, english26: .followShift)
        return KeyboardPreviewSnapshot(
            layout: .twentySixKey,
            rowHeight: rowHeight,
            interfaceStyle: .light,
            candidateTier: 17,
            keyStyle: style,
            shiftActive: false,
            composition: KeyboardPreviewCopy.composition,
            candidates: KeyboardPreviewCopy.candidates,
            paths: [],
            metrics: KeyboardKeyMetrics(
                characterPointSize: 17, functionPointSize: 15, spacePointSize: 14, symbolPointSize: 22,
                cornerRadius: 9, bold: false, rowHeight: rowHeight, horizontalSpacing: 6, verticalSpacing: 8,
                groupSpacing: 10, liquidGlassEnabled: false),
            accessibilityLabel: KeyboardPreviewCopy.previewLayoutTitle
        )
    }

    private var preview: some View {
        let width =
            draft.previewWidth > 0
            ? draft.previewWidth
            : KeyboardAppearanceHeightDraft.previewWidth(screenWidth: CGFloat(sceneWidth))
        return VStack(spacing: 8) {
            KeyboardHeightDragHitStrip(draft: $draft, sceneHeight: sceneHeight)
            ViewThatFits(in: .horizontal) {
                actionRow
                VStack(spacing: 8) { actionRowContents }
            }
            KeyboardSurfacePreview(environment: PreviewEnvironment(snapshot: previewSnapshot))
                .frame(height: max(draft.previewHeight - KeyboardAppearanceHeightDraft.minimumHitStripHeight - 52, 120))
                .allowsHitTesting(true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(KeyboardPreviewCopy.previewLayoutTitle)
        }
        .frame(width: width > 0 ? width : nil)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .padding(.bottom, AppSpacing.screen)
        .background(Color(.secondarySystemBackground))
    }

    private var actionRow: some View {
        HStack(spacing: 8) { actionRowContents }
    }

    @ViewBuilder
    private var actionRowContents: some View {
        AppActionButton(
            title: KeyboardPreviewCopy.reset, systemImage: "arrow.counterclockwise", prominence: .secondary,
            minHeight: 44
        ) {
            showingResetSheet = true
        }
        .accessibilityIdentifier("keyboardHeight.reset")
        AppActionButton(title: KeyboardPreviewCopy.cancel, systemImage: "xmark", prominence: .secondary, minHeight: 44)
        {
            draft.cancel()
            dismiss()
        }
        AppActionButton(
            title: KeyboardPreviewCopy.confirm, systemImage: "checkmark", prominence: .primary, minHeight: 44
        ) {
            draft.confirm(sceneHeight: sceneHeight, defaults: defaults)
        }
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
