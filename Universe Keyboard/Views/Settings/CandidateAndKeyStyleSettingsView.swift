import KeyboardCore
import KeyboardPreviewUI
import SwiftUI

/// Subpage B. Font and key-style controls stay above a fixed, non-interactive keyboard.
/// The preview layout picker never writes `keyboard_layout_style` or a scheme binding.
struct CandidateAndKeyStyleSettingsView: View {
    var anchor: String? = nil
    let initialSegment: Int
    let scrollAnchor: String?
    @State private var segment: Int
    @State private var fontModel: CandidateFontSettingsPageModel
    @State private var keySize: Int
    @State private var keyBold: Bool
    @State private var chinese26: String
    @State private var chinese9: String
    @State private var english26: String
    @State private var previewLayout: KeyboardLayoutStyle
    @State private var hidesTabBar = true
    private let defaults: UserDefaults?

    init(anchor: String? = nil, defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: universeAppGroupID)
        self.anchor = anchor
        self.defaults = store
        let segment = KeyboardAppearanceRouting.segment(for: anchor)
        initialSegment = segment.rawValue
        scrollAnchor = KeyboardAppearanceRouting.scrollTarget(for: anchor)
        _segment = State(initialValue: segment.rawValue)
        _fontModel = State(initialValue: CandidateFontSettingsPageModel(defaults: store))
        let style = CharacterKeyStyle(defaults: store)
        _keySize = State(initialValue: style.size)
        _keyBold = State(initialValue: style.bold)
        _chinese26 = State(initialValue: style.chinese26.rawValue)
        _chinese9 = State(initialValue: style.chinese9.rawValue)
        _english26 = State(initialValue: style.english26.rawValue)
        _previewLayout = State(initialValue: KeyboardLayoutPreviewSelection.loaded(from: store))
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppSpacing.section) {
                        controls
                        Text(CandidateFontSettingsCopy.footer)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(AppSpacing.screen)
                }
                preview
            }
            .onAppear {
                if let scrollAnchor {
                    proxy.scrollTo(scrollAnchor, anchor: .top)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(KeyboardPreviewCopy.styleTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(hidesTabBar ? .hidden : .visible, for: .tabBar)
        .onAppear { hidesTabBar = true }
        .onDisappear { hidesTabBar = false }
    }

    private var controls: some View {
        AppCard {
            VStack(alignment: .leading, spacing: AppSpacing.section) {
                Picker(KeyboardPreviewCopy.hubTitle, selection: $segment) {
                    Text(CandidateFontSettingsCopy.title).tag(KeyboardStyleSettingsSegment.candidateSize.rawValue)
                    Text(KeyboardPreviewCopy.keySegment).tag(KeyboardStyleSettingsSegment.keyStyle.rawValue)
                }
                .pickerStyle(.segmented)
                .id("style.keys")

                if segment == KeyboardStyleSettingsSegment.candidateSize.rawValue {
                    AppSlider(
                        value: Binding(get: { Double(fontModel.tier) }, set: { fontModel.select(Int($0)) }),
                        in: CandidateFontSettingsPageModel.sliderRange,
                        step: CandidateFontSettingsPageModel.sliderStep,
                        accessibilityLabel: CandidateFontSettingsCopy.title,
                        accessibilityValueText: fontAccessibility)
                    sizeCaptions
                } else {
                    AppSlider(
                        value: Binding(
                            get: { Double(keySize) },
                            set: {
                                keySize = Int($0)
                                CharacterKeyStyle.saveSize(keySize, defaults: defaults)
                            }),
                        in: 13...22,
                        step: 1,
                        accessibilityLabel: "字符字号",
                        accessibilityValueText: keySizeAccessibility
                    )
                    .id("style.size")
                    sizeCaptions
                    Toggle(
                        KeyboardPreviewCopy.bold,
                        isOn: Binding(
                            get: { keyBold },
                            set: {
                                keyBold = $0
                                defaults?.set($0, forKey: CharacterKeyStyle.boldKey)
                            })
                    )
                    .id("style.bold")
                    VStack(alignment: .leading, spacing: AppSpacing.group) {
                        casePicker(
                            KeyboardPreviewCopy.caseChinese26,
                            selection: $chinese26,
                            key: CharacterKeyStyle.chinese26Key)
                        casePicker(
                            KeyboardPreviewCopy.caseChinese9,
                            selection: $chinese9,
                            key: CharacterKeyStyle.chinese9Key)
                        casePicker(
                            KeyboardPreviewCopy.caseEnglish26,
                            selection: $english26,
                            key: CharacterKeyStyle.english26Key,
                            followsShift: true)
                    }
                    .id("style.case")
                }

                Picker(KeyboardPreviewCopy.previewLayoutTitle, selection: $previewLayout) {
                    Text(KeyboardPreviewCopy.previewTwentySix).tag(KeyboardLayoutStyle.twentySixKey)
                    Text(KeyboardPreviewCopy.previewNine).tag(KeyboardLayoutStyle.nineKey)
                }
                .pickerStyle(.segmented)
            }
        }
    }

    /// Real UIKit surface. Layout switching stays on `previewLayout` and never writes the scheme.
    private var preview: some View {
        KeyboardSurfacePreview(environment: PreviewEnvironment(snapshot: styleSnapshot))
            .frame(height: 280)
            .padding(.horizontal, AppSpacing.screen)
            .padding(.bottom, AppSpacing.screen)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(KeyboardPreviewSnapshot.accessibilityDescription)
    }

    private var styleSnapshot: KeyboardPreviewSnapshot {
        let style = currentStyle
        let rowHeight: CGFloat = 42
        return KeyboardPreviewSnapshot(
            layout: previewLayout,
            rowHeight: rowHeight,
            interfaceStyle: .unspecified,
            candidateTier: fontModel.tier,
            keyStyle: style,
            shiftActive: false,
            composition: KeyboardPreviewSnapshot.sampleComposition,
            candidates: KeyboardPreviewSnapshot.sampleCandidates,
            paths: previewLayout == .nineKey ? KeyboardPreviewSnapshot.samplePaths : [],
            metrics: KeyboardKeyMetrics(
                characterPointSize: CGFloat(style.size),
                functionPointSize: 15,
                spacePointSize: 14,
                symbolPointSize: 22,
                cornerRadius: 9,
                bold: style.bold,
                rowHeight: rowHeight,
                horizontalSpacing: 6,
                verticalSpacing: 8,
                groupSpacing: 10,
                liquidGlassEnabled: false
            ),
            accessibilityLabel: KeyboardPreviewSnapshot.accessibilityDescription
        )
    }

    private var currentStyle: CharacterKeyStyle {
        CharacterKeyStyle(
            size: keySize,
            bold: keyBold,
            chinese26: CharacterKeyStyle.ChineseCase(rawValue: chinese26) ?? .upper,
            chinese9: CharacterKeyStyle.ChineseCase(rawValue: chinese9) ?? .upper,
            english26: CharacterKeyStyle.EnglishCase(rawValue: english26) ?? .followShift
        )
    }

    private var sizeCaptions: some View {
        HStack {
            Text("小")
            Spacer()
            Text("大")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private var fontAccessibility: String {
        fontModel.tier == 17 ? "默认" : (fontModel.tier < 17 ? "较小" : "较大")
    }

    private var keySizeAccessibility: String {
        keySize == 17 ? "默认" : (keySize < 17 ? "较小" : "较大")
    }

    /// Left label stays visible. The picker's own label is hidden so VoiceOver
    /// announces the row once: label, then the selected value.
    private func casePicker(
        _ title: String,
        selection: Binding<String>,
        key: String,
        followsShift: Bool = false
    ) -> some View {
        LabeledContent {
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
            .labelsHidden()
            .pickerStyle(.menu)
        } label: {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
