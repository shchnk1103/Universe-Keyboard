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
    @State private var previewSession = KeyboardHeightAdjustmentPageSession(mode: .stylePreview)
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
                KeyboardHeightInputHost(session: previewSession)
                    .frame(width: 1, height: 1)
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
        .onAppear {
            hidesTabBar = true
            defaults?.set(previewLayout.rawValue, forKey: KeyboardPreviewNotification.layoutKey)
            previewSession.beginIfNeeded()
        }
        .onDisappear {
            previewSession.end()
            defaults?.removeObject(forKey: KeyboardPreviewNotification.layoutKey)
            KeyboardPreviewNotification.post()
            hidesTabBar = false
        }
        .onChange(of: fontModel.tier) { _, _ in KeyboardPreviewNotification.post() }
        .onChange(of: keySize) { _, _ in KeyboardPreviewNotification.post() }
        .onChange(of: keyBold) { _, _ in KeyboardPreviewNotification.post() }
        .onChange(of: chinese26) { _, _ in KeyboardPreviewNotification.post() }
        .onChange(of: chinese9) { _, _ in KeyboardPreviewNotification.post() }
        .onChange(of: english26) { _, _ in KeyboardPreviewNotification.post() }
        .onChange(of: previewLayout) { _, layout in
            defaults?.set(layout.rawValue, forKey: KeyboardPreviewNotification.layoutKey)
            KeyboardPreviewNotification.post()
        }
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
                        accessibilityLabel: String(localized: "字符字号"),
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

    /// 这一页不再画假键盘：真实扩展由隐藏输入宿主唤出，按 `previewLayout`
    /// 与共享设置渲染；未启用时给出启用与重新唤出指引。
    private var preview: some View {
        VStack(spacing: 8) {
            Text(String(localized: "若未显示 Universe Keyboard，请先在系统设置中启用，再使用地球键切换。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(String(localized: "重新打开预览键盘")) { previewSession.reopen() }
        }
        .padding(AppSpacing.screen)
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
            Text(String(localized: "小"))
            Spacer()
            Text(String(localized: "大"))
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private var fontAccessibility: String {
        fontModel.tier == 17
            ? String(localized: "默认") : (fontModel.tier < 17 ? String(localized: "较小") : String(localized: "较大"))
    }

    private var keySizeAccessibility: String {
        keySize == 17 ? String(localized: "默认") : (keySize < 17 ? String(localized: "较小") : String(localized: "较大"))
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
                if followsShift { Text(String(localized: "跟随 Shift")).tag("followShift") }
                Text(String(localized: "大写")).tag("upper")
                Text(String(localized: "小写")).tag("lower")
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
