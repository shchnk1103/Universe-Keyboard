import KeyboardCore
import SwiftUI

/// 高级输入功能独立页（保留给 Search 深链 `.advancedInput` 与方案详情页跳转）。
struct RimeAdvancedInputSettingsView: View {
    @Bindable var store: RimeSettingsStore

    var body: some View {
        Form {
            RimeAdvancedInputSettingsContent(store: store)
        }
        .navigationTitle(String(localized: "高级输入功能"))
        .tint(.primary)
        .onAppear { store.load() }
        .onDisappear {
            Task { await store.triggerPendingDeploymentIfNeeded() }
        }
    }
}

/// PB-015 PR-4（M4）：高级输入功能的可复用 Form 区块。
///
/// 同一份控件同时用于：
/// - 独立页 `RimeAdvancedInputSettingsView`（Search 深链 `.advancedInput`）；
/// - `RimeSettingsView` 方案页嵌入（设计 r2 §4「嵌入既有 View 复用，不复制控件」）。
/// 方案不支持时的「无法开启」弹窗随内容走，两种宿主行为一致。
struct RimeAdvancedInputSettingsContent: View {
    @Bindable var store: RimeSettingsStore
    @State private var showUnsupportedAlert = false

    private let groups: [AdvancedInputFeatureGroup] = [
        .init(
            title: String(localized: "日期与时间"),
            footer: String(localized: "用于快速输入日期、时间、星期和农历信息。"),
            features: [.dateTime, .lunar]
        ),
        .init(
            title: String(localized: "计算与数字"),
            footer: String(localized: "用于简单计算、数字大写和金额格式转换。"),
            features: [.calculator, .numberConversion]
        ),
        .init(
            title: String(localized: "编码与工具"),
            footer: String(localized: "用于输入特殊编码、编号和辅助查询内容。"),
            features: [.unicode, .uuid, .vMode, .search]
        ),
        .init(
            title: String(localized: "候选优化"),
            footer: String(localized: "用于优化候选质量，减少不需要的候选或提示可能的输入问题。"),
            features: [.correction, .longWordCandidates, .pinyinCandidateFilter, .englishCandidateFilter]
        ),
        .init(
            title: String(localized: "输入辅助"),
            footer: String(localized: "用于选字和英文大小写相关辅助。"),
            features: [.selectCharacter, .autoCapitalization]
        ),
    ]

    var body: some View {
        Group {
            masterSection
            usageSection
            featureGroupSections
        }
    }

    private var masterSection: some View {
        Section {
            // Unsupported: constant off binding so SwiftUI cannot clobber stored prefs.
            if store.supportsProductAdvancedInput {
                Toggle(String(localized: "启用高级输入功能"), isOn: liveMasterBinding)
                    .toggleStyle(.appSwitch)
            } else {
                Toggle(String(localized: "启用高级输入功能"), isOn: .constant(false))
                    .toggleStyle(.appSwitch)
                    .disabled(true)
                    .contentShape(Rectangle())
                    .onTapGesture { showUnsupportedAlert = true }
                    .alert(String(localized: "无法开启"), isPresented: $showUnsupportedAlert) {
                        Button(String(localized: "好"), role: .cancel) {}
                    } message: {
                        Text(
                            String(
                                localized:
                                    "当前方案（\(store.settingsCapabilitySchemeDisplayName)）暂不支持该功能。请切换到支持的方案（如雾凇拼音）后再试。")
                        )
                    }
            }

            Text(store.activeSchemaAdvancedInputStatusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text(String(localized: "当前方案"))
        } footer: {
            if store.supportsProductAdvancedInput {
                Text(String(localized: "这些是你的偏好设置。只有当前布局使用的方案支持时，开关才可以调整并在重新部署后生效。切换方案不会清空你已保存的选择。"))
            } else {
                Text(String(localized: "当前布局绑定的方案不支持这些高级输入功能。已保存的偏好会保留，切回雾凇等支持方案后自动恢复，无需重新选择。"))
            }
        }
    }

    private var usageSection: some View {
        Section {
            ForEach(
                RimeSchemeNativeUsageGuide.advancedInputTips(
                    for: store.settingsCapabilitySchemaID
                )
            ) { tip in
                AdvancedInputHelpRow(title: tip.title, examples: tip.examples)
            }
        } header: {
            Text(String(localized: "怎么使用（\(store.settingsCapabilitySchemeDisplayName)）"))
        } footer: {
            Text(
                RimeSchemeNativeUsageGuide.advancedInputHelpFooter(
                    for: store.settingsCapabilitySchemaID
                )
            )
        }
    }

    private var featureGroupSections: some View {
        ForEach(groups) { group in
            Section {
                ForEach(group.features) { feature in
                    AdvancedInputFeatureToggle(
                        feature: feature,
                        isOn: store.supportsProductAdvancedInput
                            ? liveFeatureBinding(for: feature)
                            : .constant(false),
                        isSupported: store.advancedInputFeatureIsSupported(feature),
                        masterEnabled: store.advancedInputMasterEnabled
                    )
                }
            } header: {
                Text(group.title)
            } footer: {
                Text(group.footer)
            }
            .disabled(!store.supportsProductAdvancedInput || !store.advancedInputMasterEnabled)
            .foregroundStyle(
                store.supportsProductAdvancedInput && store.advancedInputMasterEnabled
                    ? .primary
                    : .secondary
            )
        }
    }

    private var liveMasterBinding: Binding<Bool> {
        Binding {
            store.advancedInputMasterEnabled
        } set: { newValue in
            guard store.supportsProductAdvancedInput else { return }
            store.advancedInputMasterEnabled = newValue
            store.saveAdvancedInputSettings()
        }
    }

    private func liveFeatureBinding(for feature: RimeAdvancedInputFeature) -> Binding<Bool> {
        Binding {
            store.isAdvancedInputFeatureEnabled(feature)
        } set: { newValue in
            guard store.supportsProductAdvancedInput else { return }
            store.setAdvancedInputFeature(feature, enabled: newValue)
        }
    }
}

private struct AdvancedInputFeatureToggle: View {
    let feature: RimeAdvancedInputFeature
    @Binding var isOn: Bool
    let isSupported: Bool
    let masterEnabled: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(feature.displayTitle)
                    .font(.body)
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                AdvancedInputExamplesView(examples: feature.examples)
            }
        }
        .toggleStyle(.appSwitch)
        .padding(.vertical, 2)
    }

    private var description: String {
        if !isSupported {
            return String(localized: "当前方案暂不支持。你的选择会保留，切换到支持的方案后可用。")
        }
        if !masterEnabled {
            return String(localized: "总开关关闭后，这项暂时不会生效。")
        }
        return feature.displayDescription
    }
}

private struct AdvancedInputHelpRow: View {
    let title: String
    let examples: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.body)
            Text(examples)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

private struct AdvancedInputExamplesView: View {
    let examples: [AdvancedInputExample]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(examples) { example in
                HStack(alignment: .top, spacing: 8) {
                    Text(example.input)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(minWidth: 58, alignment: .leading)
                    Text(example.output)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.top, 3)
    }
}

private struct AdvancedInputExample: Identifiable {
    var id: String { input }
    let input: String
    let output: String
}

private struct AdvancedInputFeatureGroup: Identifiable {
    var id: String { title }
    let title: String
    let footer: String
    let features: [RimeAdvancedInputFeature]
}

private extension RimeAdvancedInputFeature {
    var displayTitle: String {
        switch self {
        case .dateTime:
            return String(localized: "日期与时间")
        case .lunar:
            return String(localized: "农历")
        case .calculator:
            return String(localized: "计算器")
        case .numberConversion:
            return String(localized: "数字大写")
        case .unicode:
            return String(localized: "特殊字符")
        case .uuid:
            return String(localized: "随机编号")
        case .vMode:
            return String(localized: "更多符号入口")
        case .search:
            return String(localized: "辅助查询")
        case .correction:
            return String(localized: "输入提示")
        case .longWordCandidates:
            return String(localized: "长词候选优化")
        case .pinyinCandidateFilter:
            return String(localized: "拼音候选优化")
        case .englishCandidateFilter:
            return String(localized: "英文候选降噪")
        case .selectCharacter:
            return String(localized: "选字辅助")
        case .autoCapitalization:
            return String(localized: "英文大小写辅助")
        }
    }

    var displayDescription: String {
        switch self {
        case .dateTime:
            return String(localized: "输入简短触发词时显示当前日期、时间、星期等候选。")
        case .lunar:
            return String(localized: "显示农历日期相关候选。")
        case .calculator:
            return String(localized: "输入简单算式时显示计算结果。")
        case .numberConversion:
            return String(localized: "把数字转换成中文大写或金额格式。")
        case .unicode:
            return String(localized: "辅助输入不常用符号或编码内容。")
        case .uuid:
            return String(localized: "快速生成随机编号。")
        case .vMode:
            return String(localized: "输入特定前缀时显示更多符号和特殊内容。")
        case .search:
            return String(localized: "提供辅助查询类候选。")
        case .correction:
            return String(localized: "提示可能的输入问题，帮助减少错选。")
        case .longWordCandidates:
            return String(localized: "优化较长词语的候选表现。")
        case .pinyinCandidateFilter:
            return String(localized: "减少不需要的拼音相关候选。")
        case .englishCandidateFilter:
            return String(localized: "降低英文候选对中文输入的干扰。")
        case .selectCharacter:
            return String(localized: "提供按字选择的辅助候选。")
        case .autoCapitalization:
            return String(localized: "辅助英文大小写相关输入。")
        }
    }

    var examples: [AdvancedInputExample] {
        switch self {
        case .dateTime:
            return [
                .init(input: "rq", output: String(localized: "日期：2026-06-19、2026/06/19、2026年6月19日")),
                .init(input: "sj", output: String(localized: "时间：15:xx、15:xx:xx、下午 03:xx")),
                .init(input: "xq", output: String(localized: "星期：星期五、礼拜五、周五")),
                .init(input: "dt", output: String(localized: "日期时间：ISO 格式、普通日期时间、紧凑格式")),
                .init(input: "ts", output: String(localized: "时间戳：10 位 Unix 时间戳")),
                .init(input: "rqzh", output: String(localized: "中文日期：二〇二六年六月十九日")),
                .init(input: "rqen", output: String(localized: "英文日期：19 June 2026、June 19, 2026")),
            ]
        case .lunar:
            return [
                .init(input: "nl", output: String(localized: "今日农历：类似「丙午马年正月初一」")),
                .init(input: "N20260619", output: String(localized: "指定日期转农历：格式为 N + 年月日")),
            ]
        case .calculator:
            return [
                .init(input: "cC1+2*3", output: String(localized: "计算结果：7，也会显示原算式结果"))
            ]
        case .numberConversion:
            return [
                .init(input: "R1234.56", output: String(localized: "数字/金额大写：人民币大写等格式"))
            ]
        case .unicode:
            return [
                .init(input: "U62fc", output: String(localized: "特殊字符：得到「拼」，并给出相邻编码候选"))
            ]
        case .uuid:
            return [
                .init(input: "uuid", output: String(localized: "随机编号：生成一个 UUID v4"))
            ]
        case .vMode:
            return [
                .init(input: "v...", output: String(localized: "更多符号：按方案内置前缀显示符号和特殊内容"))
            ]
        case .search:
            return [
                .init(input: String(localized: "自动"), output: String(localized: "辅助查询：在候选栏补充相关查询类结果"))
            ]
        case .correction:
            return [
                .init(input: String(localized: "自动"), output: String(localized: "输入提示：发现可能输错时给出提示候选"))
            ]
        case .longWordCandidates:
            return [
                .init(input: String(localized: "自动"), output: String(localized: "长词优化：输入较长拼音时改善候选表现"))
            ]
        case .pinyinCandidateFilter:
            return [
                .init(input: String(localized: "自动"), output: String(localized: "拼音降噪：减少不需要的拼音类候选"))
            ]
        case .englishCandidateFilter:
            return [
                .init(input: String(localized: "自动"), output: String(localized: "英文降噪：降低英文候选对中文输入的干扰"))
            ]
        case .selectCharacter:
            return [
                .init(input: String(localized: "自动"), output: String(localized: "选字辅助：需要逐字选择时显示辅助候选"))
            ]
        case .autoCapitalization:
            return [
                .init(input: String(localized: "英文"), output: String(localized: "大小写辅助：在英文输入场景中辅助大小写"))
            ]
        }
    }
}

#Preview {
    NavigationStack {
        RimeAdvancedInputSettingsView(store: RimeSettingsStore())
    }
}
