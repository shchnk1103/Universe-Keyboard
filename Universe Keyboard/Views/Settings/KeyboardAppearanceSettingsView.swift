import KeyboardCore
import SwiftUI
import UIKit

/// Live state of the draggable keyboard-height preview well.
///
/// Contract (UI4-HEIGHT-001 keeps clamping `40...upper` and App Group persistence):
/// - a continuous drag only moves `wellHeight`; `UserDefaults` is touched once, on
///   finger-up, by `commit`;
/// - `commit` maps the current well through `KeyboardHeightSettings.rowHeight` against
///   the scene geometry reported *at that moment*, so a rotation or window resize
///   during the drag cannot persist a row height that no longer fits;
/// - rejected geometry restores the last committed preview and leaves storage alone.
struct KeyboardAppearanceHeightDraft {
    static let key = "keyboard_private_row_height"
    /// Draggable well range; mirrors the `80...160` well the row-height mapping expects.
    static let minimumWellHeight: CGFloat = 80
    static let maximumWellHeight: CGFloat = 160

    var wellHeight: CGFloat = 120
    private(set) var committedWellHeight: CGFloat = 120
    private var dragStartWellHeight: CGFloat?

    /// True between `beginDrag()` and `endDrag(...)`; a scene-geometry change during a
    /// drag must not overwrite the preview the finger is still controlling.
    var isDragging: Bool { dragStartWellHeight != nil }

    mutating func restore(_ height: CGFloat) {
        wellHeight = height
        committedWellHeight = height
    }

    /// Finger-down: remembers the preview the drag started from (idempotent).
    mutating func beginDrag() {
        if dragStartWellHeight == nil { dragStartWellHeight = wellHeight }
    }

    /// Finger-moving: moves the preview only. Never writes to `UserDefaults`.
    mutating func updateDrag(translation: CGFloat) {
        guard let start = dragStartWellHeight else { return }
        wellHeight = min(
            max(start + translation, Self.minimumWellHeight),
            Self.maximumWellHeight
        )
    }

    /// Finger-up: commits the preview once and ends the drag.
    @discardableResult
    mutating func endDrag(sceneHeight: Double, defaults: UserDefaults?) -> Bool {
        dragStartWellHeight = nil
        return commit(sceneHeight: sceneHeight, defaults: defaults)
    }

    /// Commits the current preview; called on finger-up and by the accessibility
    /// increment/decrement actions. Returns false when the geometry is rejected.
    @discardableResult
    mutating func commit(sceneHeight: Double, defaults: UserDefaults?) -> Bool {
        guard let defaults,
            let value = try? KeyboardHeightSettings.rowHeight(wellHeight: Double(wellHeight), sceneHeight: sceneHeight)
        else {
            wellHeight = committedWellHeight
            return false
        }
        defaults.set(value, forKey: Self.key)
        committedWellHeight = wellHeight
        return true
    }
}

struct KeyboardAppearanceSettingsView: View {
    var anchor: String? = nil
    @State private var sceneHeight: Double = 0
    @State private var heightDraft = KeyboardAppearanceHeightDraft()
    @State private var segment = 0
    @State private var fontModel = CandidateFontSettingsPageModel()
    @State private var keySize = 17
    @State private var keyBold = false
    @State private var chinese26 = "upper"
    @State private var chinese9 = "upper"
    @State private var english26 = "followShift"
    private let heightKey = "keyboard_private_row_height"
    private var defaults: UserDefaults? { UserDefaults(suiteName: universeAppGroupID) }
    private var minWell: CGFloat { KeyboardAppearanceHeightDraft.minimumWellHeight }
    private var maxWell: CGFloat { KeyboardAppearanceHeightDraft.maximumWellHeight }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: AppSpacing.section) {
                    Text("键盘高度").font(.headline)
                    AppCard {
                        VStack(spacing: 4) {
                            ForEach(0..<4) { _ in
                                RoundedRectangle(cornerRadius: AppRadius.control)
                                    .fill(Color.secondary.opacity(0.25))
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .frame(height: heightDraft.wellHeight)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    heightDraft.beginDrag()
                                    heightDraft.updateDrag(translation: value.translation.height)
                                }
                                .onEnded { _ in
                                    heightDraft.endDrag(sceneHeight: sceneHeight, defaults: defaults)
                                }
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("键盘高度")
                        .accessibilityAdjustableAction { direction in
                            let previous = heightDraft.wellHeight
                            switch direction {
                            case .increment: heightDraft.wellHeight = min(maxWell, heightDraft.wellHeight + 8)
                            case .decrement: heightDraft.wellHeight = max(minWell, heightDraft.wellHeight - 8)
                            @unknown default: return
                            }
                            if heightDraft.wellHeight == previous {
                                UIAccessibility.post(notification: .announcement, argument: "已到边界")
                            } else if commitHeight() {
                                UIAccessibility.post(
                                    notification: .announcement, argument: direction == .increment ? "已调高" : "已调低")
                            }
                        }
                    }
                    .id("appearance.height")
                    Text(KeyboardHeightSettingsCopy.fullAccessExplanation)
                        .font(.caption).foregroundStyle(.secondary)
                    NavigationLink("重新打开调节键盘") { KeyboardHeightSettingsView() }

                    AppCard {
                        VStack(spacing: AppSpacing.section) {
                            Group {
                                if segment == 0 {
                                    CandidateFontPreview(tier: fontModel.tier)
                                        .accessibilityLabel(CandidateFontSettingsCopy.preview)
                                } else {
                                    HStack {
                                        ForEach(["A", "WXYZ", ","], id: \.self) { label in
                                            Text(label).font(
                                                .system(size: CGFloat(keySize), weight: keyBold ? .bold : .regular)
                                            )
                                            .frame(maxWidth: .infinity, minHeight: 40)
                                        }
                                    }
                                }
                            }
                            Picker("键盘外观", selection: $segment) {
                                Text(CandidateFontSettingsCopy.title).tag(0)
                                Text("字符键样式").tag(1)
                            }.pickerStyle(.segmented)
                            if segment == 0 {
                                AppSlider(
                                    value: Binding(get: { Double(fontModel.tier) }, set: { fontModel.select(Int($0)) }),
                                    in: CandidateFontSettingsPageModel.sliderRange,
                                    step: CandidateFontSettingsPageModel.sliderStep,
                                    accessibilityLabel: CandidateFontSettingsCopy.title,
                                    accessibilityValueText: fontModel.accessibilityValue)
                                sizeCaptions
                            } else {
                                AppSlider(
                                    value: Binding(
                                        get: { Double(keySize) },
                                        set: {
                                            keySize = Int($0)
                                            CharacterKeyStyle.saveSize(keySize, defaults: defaults)
                                        }), in: 13...22, step: 1, accessibilityLabel: "字符字号")
                                sizeCaptions
                                Toggle(
                                    "加粗",
                                    isOn: Binding(
                                        get: { keyBold },
                                        set: {
                                            keyBold = $0
                                            defaults?.set($0, forKey: CharacterKeyStyle.boldKey)
                                        }))
                                casePicker("中文 26 键", selection: $chinese26, key: CharacterKeyStyle.chinese26Key)
                                casePicker("中文九宫格", selection: $chinese9, key: CharacterKeyStyle.chinese9Key)
                                casePicker(
                                    "英文 26 键", selection: $english26, key: CharacterKeyStyle.english26Key,
                                    followsShift: true)
                            }
                        }
                    }.id("style.keys")
                    Text(CandidateFontSettingsCopy.footer).font(.caption).foregroundStyle(.secondary)
                }
                .padding(AppSpacing.screen)
            }
            .onAppear {
                let style = CharacterKeyStyle(defaults: defaults)
                keySize = style.size
                keyBold = style.bold
                chinese26 = style.chinese26.rawValue
                chinese9 = style.chinese9.rawValue
                english26 = style.english26.rawValue
                if let anchor {
                    if anchor.hasPrefix("style."), anchor != "style.candidate" { segment = 1 }
                    proxy.scrollTo(anchor.hasPrefix("style.") ? "style.keys" : "appearance.height")
                }
            }
        }
        .background(SceneHeightReader(height: $sceneHeight).frame(width: 0, height: 0))
        .onChange(of: sceneHeight) { _, _ in
            // The drag owns the preview until finger-up; only a settled page re-derives
            // it from the saved row height and the new geometry.
            if !heightDraft.isDragging { restoreHeightPreview() }
        }
        .navigationTitle("键盘外观")
    }

    private var sizeCaptions: some View {
        HStack {
            Text("小"); Spacer(); Text("大")
        }.font(.caption2).foregroundStyle(.secondary)
    }

    private func casePicker(_ title: String, selection: Binding<String>, key: String, followsShift: Bool = false)
        -> some View
    {
        Picker(
            title,
            selection: Binding(
                get: { selection.wrappedValue },
                set: {
                    selection.wrappedValue = $0
                    defaults?.set($0, forKey: key)
                })
        ) {
            if followsShift { Text("跟随 Shift").tag("followShift") }
            Text("大写").tag("upper")
            Text("小写").tag("lower")
        }
    }

    private func restoreHeightPreview() {
        guard let defaults, sceneHeight.isFinite, sceneHeight > 0 else { return }
        let upper = ((sceneHeight * 0.5 - 108) / 4).rounded(.down)
        guard upper.isFinite, upper >= 40, upper < Double(Int.max) else { return }
        let saved = (defaults.object(forKey: heightKey) as? Int) ?? KeyboardHeightSettings.defaultRowHeight
        let fraction = upper == 40 ? 0 : min(max((Double(saved) - 40) / (upper - 40), 0), 1)
        heightDraft.restore(minWell + CGFloat(fraction) * (maxWell - minWell))
    }

    @discardableResult
    private func commitHeight() -> Bool {
        heightDraft.commit(sceneHeight: sceneHeight, defaults: defaults)
    }
}

private struct SceneHeightReader: UIViewRepresentable {
    @Binding var height: Double
    func makeUIView(context: Context) -> SceneHeightView {
        let view = SceneHeightView()
        view.report = { height = $0 }
        return view
    }
    func updateUIView(_ uiView: SceneHeightView, context: Context) { uiView.report = { height = $0 } }

    final class SceneHeightView: UIView {
        var report: ((Double) -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); reportHeight() }
        override func layoutSubviews() { super.layoutSubviews(); reportHeight() }
        private func reportHeight() {
            guard let scene = window?.windowScene else { return }
            let value = Double(scene.coordinateSpace.bounds.height)
            DispatchQueue.main.async { [weak self] in self?.report?(value) }
        }
    }
}
