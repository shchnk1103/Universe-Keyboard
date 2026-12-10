import KeyboardCore
import SwiftUI

/// 诊断页承接的实验类区块标题。
///
/// 「实验开关审计」自智能纠错页迁入，Release 可见；
/// 「内部实验开关」整块位于 `#if DEBUG` 编译区间内，Release 不得出现控件。
enum DiagnosticsSettingsCopy {
    static let navigationTitle = String(localized: "诊断")

    /// Release 可见的实验开关审计区块标题。
    static let experimentalAuditSectionTitle = String(localized: "实验开关审计")

    /// 「查看与管理」区块的行清单（顺序固定）。
    ///
    /// 「智能纠错」整页自原位置迁入本页作为一行（设计 r1 决策 2），因此该标题必须
    /// 出现在本页清单里、且不得再出现在根页 Nav 行清单里。
    static let reviewSectionTitle = String(localized: "查看与管理")
    static let recordsRowTitle = String(localized: "查看记录")
    static let benchmarkRowTitle = String(localized: "智能纠错")
    static let releaseEvidenceRowTitle = String(localized: "发布证据")
    static var reviewRowTitles: [String] {
        [recordsRowTitle, benchmarkRowTitle, releaseEvidenceRowTitle]
    }

    /// Debug 区间内的内部实验开关区块标题。
    static let developerExperimentSectionTitle = String(localized: "内部实验开关")

    /// 内部实验开关的两个开关标题。
    static let developerExperimentToggleTitles = [
        String(localized: "安全漏字纠错实验"),
        String(localized: "相邻转置纠错实验"),
    ]
}

/// Diagnostics control surface.
///
/// **Crash contract (Form + AsyncRenderer / libdispatch):**
/// - Never insert/remove Form sections when the master switch flips.
/// - Use shared `.toggleStyle(.appSwitch)` (system `UISwitch` chrome). Do not
///   reintroduce custom-drawn `ToggleStyle` Capsules; those correlated with
///   `SwiftUI.AsyncRenderer` / libdispatch asserts.
/// - No `.animation(_:value: loggingEnabled)` on Form sections (opacity/status).
/// - Category flags stay in a plain `@State` dictionary (no `@Observable` fan-out).
struct DiagnosticsSettingsView: View {
    @Bindable var notificationSettings: AppNotificationSettingsModel
    /// Search deep link target (`diag.audit` / `diag.evidence`).
    var anchor: String? = nil
    @State private var loggingEnabled: Bool = {
        UserDefaults(suiteName: universeAppGroupID)?.bool(forKey: "logging_enabled") ?? false
    }()
    /// category id → enabled (default true when key absent).
    @State private var categoryEnabled: [String: Bool] = DiagnosticsCategoryCatalog.loadEnabledMap()
    @State private var forceGCCheckLines: [String] = []
    @State private var forceGCCheckHeadline: String?
    @State private var advancedExpanded = false
    /// 智能纠错页迁入的「实验开关审计」数据源（Release 可见的用户审计信息）。
    private let auditModel = TypoCorrectionBenchmarkModel()
    #if DEBUG
        @State private var pasteProbeLines: [String] = []
        @State private var highFidelityEnabled = false
        @State private var keyHitboxOverlayEnabled = false
        @AppStorage(
            KeyboardAppearanceSettingsKey.liquidGlassMaterialEnabled,
            store: UserDefaults(suiteName: universeAppGroupID)
        ) private var liquidGlassMaterialEnabled = false

        @AppStorage(
            TypoCorrectionExperimentalSettings.insertionEnabledKey,
            store: UserDefaults(suiteName: universeAppGroupID)
        )
        private var experimentalInsertionEnabled = false

        @AppStorage(
            TypoCorrectionExperimentalSettings.transpositionEnabledKey,
            store: UserDefaults(suiteName: universeAppGroupID)
        )
        private var experimentalTranspositionEnabled = false

        @AppStorage(
            PasteProbeSettings.modeKey,
            store: UserDefaults(suiteName: universeAppGroupID)
        )
        private var pasteProbeModeRaw = PasteProbeMode.off.rawValue

        @State private var learnedCorrectionCount = 0
        @State private var learnedSelectionCount = 0
    #endif

    private var defaults: UserDefaults? {
        UserDefaults(suiteName: universeAppGroupID)
    }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                statusSection
                recordingControlSection
                categoriesSection
                #if DEBUG
                    highFidelitySection
                    keyHitboxOverlaySection
                    developerExperimentSection
                #endif
                reviewSection
                advancedSection
                experimentalAuditSection
            }
            .navigationTitle(DiagnosticsSettingsCopy.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .tint(.primary)
            .onAppear {
                categoryEnabled = DiagnosticsCategoryCatalog.loadEnabledMap()
                loggingEnabled = defaults?.bool(forKey: "logging_enabled") ?? false
                #if DEBUG
                    highFidelityEnabled = DiagnosticsHighFidelityConfiguration.isEnabled(in: defaults)
                    keyHitboxOverlayEnabled = DebugKeyHitboxConfiguration.isEnabled(
                        in: defaults,
                        isDebugBuild: true
                    )
                    refreshLearnedCorrectionCount()
                    Task { await notificationSettings.synchronizeDiagnosticsHighFidelityExpiryNotification() }
                #endif
                if let anchor { proxy.scrollTo(anchor, anchor: .top) }
            }
        }
    }

    // MARK: - Status (style-only updates)

    private var statusIndicator: some View {
        let text = loggingEnabled ? String(localized: "写入开启") : String(localized: "写入关闭")
        let image = loggingEnabled ? "circle.fill" : "circle"
        let color: Color = loggingEnabled ? .primary : .secondary
        return Label(text, systemImage: image)
            .foregroundStyle(color)
    }

    private var statusSection: some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                        .fill(loggingEnabled ? Color.primary : Color(.tertiarySystemFill))
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(loggingEnabled ? Color(.systemBackground) : Color.secondary)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 4) {
                    Text(loggingEnabled ? String(localized: "正在记录") : String(localized: "记录已暂停"))
                        .font(.body.weight(.semibold))
                    Text(String(localized: "仅保存在本机 App Group，不会上传。记录事件时间和操作结果的类别与计数，不含输入文字、拼音、候选或剪贴板。用于排查卡顿与引擎边界。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        Label(String(localized: "本机存储"), systemImage: "doc.text")
                        statusIndicator
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        } header: {
            Text(String(localized: "状态"))
        }
    }

    // MARK: - Master switch

    private var recordingControlSection: some View {
        Section {
            Toggle(isOn: loggingEnabledBinding) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "记录诊断数据"))
                        .font(.body)
                    Text(
                        loggingEnabled
                            ? String(localized: "键盘与主 App 可将事件写入本机诊断缓冲")
                            : String(
                                localized: "关闭后不再写入新记录；已有记录仍可查看。关闭开关后，键盘在察觉到关闭之后不再开始新的写入；察觉之前已经开始写盘的那一批会写完。不承诺具体毫秒数。")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            // System switch: native animation + Form-safe interaction path.
            .toggleStyle(.appSwitch)
        } header: {
            Text(String(localized: "记录控制"))
        } footer: {
            Text(String(localized: "复现卡顿时建议开启，并保留下方「性能」与「引擎」分类。"))
        }
    }

    private var loggingEnabledBinding: Binding<Bool> {
        Binding(
            get: { loggingEnabled },
            set: { newValue in
                loggingEnabled = newValue
                defaults?.set(newValue, forKey: "logging_enabled")
                // 009 S1c §5.10: every close advances the generation (survives reopen).
                if !newValue { DiagnosticsCloseGeneration.publishClose(to: defaults) }
            }
        )
    }

    // MARK: - Categories (always present)

    private var categoriesSection: some View {
        Section {
            ForEach(DiagnosticsCategoryCatalog.items) { item in
                categoryRow(item)
            }
        } header: {
            Text(String(localized: "记录分类"))
        } footer: {
            Text(
                loggingEnabled
                    ? String(localized: "关闭某一类可减少噪音；热路径仍应保持克制。")
                    : String(localized: "总开关关闭时分类不可改，且不会写入新事件。开启上方开关后可调整。")
            )
        }
        .disabled(!loggingEnabled)
        // Instant dim — no `.animation` on Form sections (crash surface).
        .opacity(loggingEnabled ? 1 : 0.48)
    }

    private func categoryRow(_ item: DiagnosticsCategoryCatalog.Item) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.icon)
                .font(.body)
                .foregroundStyle(loggingEnabled ? Color.primary : Color.secondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(.tertiarySystemFill))
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.body)
                Text(item.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(
                "",
                isOn: Binding(
                    get: { categoryEnabled[item.id] ?? true },
                    set: { newValue in
                        categoryEnabled[item.id] = newValue
                        defaults?.set(newValue, forKey: "log_category_\(item.id)")
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.appSwitch)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.name)，\(item.description)")
        .accessibilityValue((categoryEnabled[item.id] ?? true) ? String(localized: "开启") : String(localized: "关闭"))
    }

    #if DEBUG
        /// 智能纠错页迁入的内部实验开关（整块带 `#if DEBUG` 边界迁移，键名不改）。
        private var developerExperimentSection: some View {
            Section {
                ToggleRow(
                    title: String(localized: "实验性 Liquid Glass 材质"),
                    description: String(localized: "开启后键盘扩展会尝试使用系统公开材质层；如可读性或性能不稳定，可关闭回到统一 tint surface。"),
                    isOn: $liquidGlassMaterialEnabled
                )
                Picker(String(localized: "剪贴板 Pill 探针模式"), selection: $pasteProbeModeRaw) {
                    ForEach(PasteProbeMode.allCases, id: \.rawValue) { mode in
                        Text(mode.displayTitle).tag(mode.rawValue)
                    }
                }
                Button("刷新粘贴探针记录") {
                    let log = defaults?.string(forKey: "rime_diag_log") ?? ""
                    pasteProbeLines = log.split(separator: "\n").reversed().compactMap { line in
                        guard line.contains("paste.probe.decision ") || line.contains("paste.probe mode=") else {
                            return nil
                        }
                        return String(line)
                    }
                }
                ForEach(Array(pasteProbeLines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption).textSelection(.enabled)
                }
                Text(String(localized: "仅 Debug 构建生效：每次键盘出现执行一次所选 UIPasteboard API，并写入 DISP 诊断日志（paste.probe）。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(String(localized: "仅 Debug 构建显示并生效，用于本机真机验证。Release 构建会忽略这些开关，不会影响普通用户或测试人员。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(DiagnosticsSettingsCopy.developerExperimentToggleTitles[0], isOn: $experimentalInsertionEnabled)
                    .font(.subheadline.weight(.medium))
                    .toggleStyle(.appSwitch)
                Text(String(localized: "用于验证 niho -> nihao 这类保守 insertion 候选的展示价值。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(
                    DiagnosticsSettingsCopy.developerExperimentToggleTitles[1], isOn: $experimentalTranspositionEnabled
                )
                .font(.subheadline.weight(.medium))
                .toggleStyle(.appSwitch)
                Text(String(localized: "用于审计 nihoa -> nihao 这类 transposition 候选；当前不进入前排展示。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "本地纠错学习"))
                        .font(.subheadline.weight(.medium))
                    Text(
                        String(
                            localized:
                                "已记录 \(learnedCorrectionCount) 组、共 \(learnedSelectionCount) 次明确选择，用于 insertion / transposition 排序。"
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                AppActionButton(
                    title: String(localized: "重置实验学习记录"),
                    systemImage: "arrow.counterclockwise",
                    prominence: .destructive,
                    role: .destructive
                ) {
                    typoCorrectionLearningStore.reset()
                    learnedCorrectionCount = 0
                    learnedSelectionCount = 0
                }
                .disabled(learnedCorrectionCount == 0)
                .opacity(learnedCorrectionCount == 0 ? 0.45 : 1)
            } header: {
                Text(DiagnosticsSettingsCopy.developerExperimentSectionTitle)
            }
        }

        private var typoCorrectionLearningStore: TypoCorrectionLearningStore {
            TypoCorrectionLearningStore(
                defaults: UserDefaults(suiteName: universeAppGroupID)
            )
        }

        private func refreshLearnedCorrectionCount() {
            let records = typoCorrectionLearningStore.snapshot().records
            learnedCorrectionCount = records.count
            learnedSelectionCount = records.reduce(0) { $0 + $1.selectionCount }
        }
    #endif

    // MARK: - 实验开关审计（自智能纠错页迁入，Release 可见）

    private var experimentalAuditSection: some View {
        Section {
            HStack(spacing: 10) {
                CapsuleBadge(text: auditModel.experimentalStatusText, color: .purple)
                CapsuleBadge(text: String(localized: "通过 \(auditModel.experimentalPassRateText)"), color: .blue)
            }
            .id("diag.audit")

            Text(String(localized: "这是 V0.8/V0.9 默认关闭能力的 flag-on 本地审计，只用于判断是否值得进入真机验证，不代表键盘运行时已经启用。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 8)], spacing: 8) {
                ForEach(auditModel.experimentalGateDetails, id: \.self) { detail in
                    CapsuleBadge(text: detail, color: .secondary)
                }
            }

            ForEach(auditModel.experimentalGroupedResults) { group in
                TypoCorrectionBenchmarkGroupView(group: group)
            }
        } header: {
            Text(DiagnosticsSettingsCopy.experimentalAuditSectionTitle)
        }
    }

    // MARK: - Debug 高保真与按键检查

    #if DEBUG
        private var highFidelitySection: some View {
            Section {
                Toggle(isOn: highFidelityBinding) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "首屏高保真诊断"))
                        Text(
                            highFidelityEnabled
                                ? highFidelityExpiryDescription
                                : String(localized: "仅 Debug；记录触摸终端、候选可见状态与生命周期计数")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.appSwitch)
                .disabled(!loggingEnabled)

                Toggle(isOn: diagnosticsExpiryNotificationBinding) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "结束时通知我"))
                        Text(String(localized: "默认关闭；短时采样自动结束后发送一次本地提醒。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.appSwitch)
                .disabled(!loggingEnabled)
            } header: {
                Text(String(localized: "短时采样"))
            } footer: {
                Text(String(localized: "不记录键值、候选文字、拼音、宿主文字或 App 身份。结束提醒受「通知与提醒 > 允许 App 通知」控制。"))
            }
            .opacity(loggingEnabled ? 1 : 0.48)
        }

        private var keyHitboxOverlaySection: some View {
            Section {
                Toggle(isOn: keyHitboxOverlayBinding) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "显示按键触摸范围"))
                        Text(String(localized: "仅 Debug。橙色实线是实际命中区（按键、候选、Path），虚线是外观，不是另画的点击区。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.appSwitch)
            } header: {
                Text(String(localized: "按键检查"))
            } footer: {
                Text(String(localized: "打开后再唤出键盘：橙色实线是可点范围，青色虚线是按键外观，空格和回车也有。不影响输入；Release 构建没有此开关。"))
            }
        }

        private var keyHitboxOverlayBinding: Binding<Bool> {
            Binding(
                get: { keyHitboxOverlayEnabled },
                set: { newValue in
                    keyHitboxOverlayEnabled = newValue
                    defaults?.set(newValue, forKey: DebugKeyHitboxConfiguration.enabledKey)
                }
            )
        }

        private var highFidelityBinding: Binding<Bool> {
            Binding(
                get: { highFidelityEnabled },
                set: { newValue in
                    highFidelityEnabled = newValue
                    if newValue {
                        defaults?.set(
                            Date().addingTimeInterval(DiagnosticsHighFidelityConfiguration.duration),
                            forKey: DiagnosticsHighFidelityConfiguration.expirationKey
                        )
                    } else {
                        defaults?.removeObject(forKey: DiagnosticsHighFidelityConfiguration.expirationKey)
                    }
                    Task { await notificationSettings.synchronizeDiagnosticsHighFidelityExpiryNotification() }
                }
            )
        }

        private var diagnosticsExpiryNotificationBinding: Binding<Bool> {
            Binding(
                get: {
                    notificationSettings.isCategoryEnabled(.diagnosticsHighFidelityExpiry)
                },
                set: { enabled in
                    Task {
                        await notificationSettings.setCategorySelected(
                            enabled,
                            category: .diagnosticsHighFidelityExpiry
                        )
                    }
                }
            )
        }

        private var highFidelityExpiryDescription: String {
            guard let expiration = DiagnosticsHighFidelityConfiguration.expiration(in: defaults) else {
                return String(localized: "已开启；将在 30 分钟内自动到期")
            }
            return String(localized: "已开启；将于 \(expiration.formatted(date: .omitted, time: .shortened)) 自动关闭")
        }
    #endif

    // MARK: - Review

    private var reviewSection: some View {
        Section {
            NavigationLink {
                DiagnosticsView()
            } label: {
                HStack {
                    Label(DiagnosticsSettingsCopy.recordsRowTitle, systemImage: "doc.text.magnifyingglass")
                    Spacer()
                    Text(String(localized: "实时预览"))
                        .foregroundStyle(.secondary)
                }
            }

            // 智能纠错整页自原位置迁入本页（设计 r1 决策 2）：单入口，本周转。
            NavigationLink {
                TypoCorrectionBenchmarkView()
            } label: {
                Label(DiagnosticsSettingsCopy.benchmarkRowTitle, systemImage: "wand.and.stars")
            }

            NavigationLink {
                ReleaseEvidenceView()
            } label: {
                HStack {
                    Label(DiagnosticsSettingsCopy.releaseEvidenceRowTitle, systemImage: "checklist")
                    Spacer()
                    Text(String(localized: "Beta / 外部候选"))
                        .foregroundStyle(.secondary)
                }
            }
            .id("diag.evidence")
        } header: {
            Text(DiagnosticsSettingsCopy.reviewSectionTitle)
        } footer: {
            Text(String(localized: "可在记录页刷新、筛选、复制或清空；发布证据页只保存有限字段。请勿分享含敏感上下文的日志。"))
        }
    }

    // MARK: - Advanced

    private var advancedSection: some View {
        Section {
            DisclosureGroup(isExpanded: $advancedExpanded) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(String(localized: "以下工具面向九键 Schema 卫生与部署排查，日常使用无需打开。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        present(diagnostic: T9SchemaForceGCDiagnosticsRunner.runAndLog())
                    } label: {
                        Label(String(localized: "检查九键 Schema / force_gc"), systemImage: "doc.text.magnifyingglass")
                    }

                    Button {
                        present(diagnostic: T9SchemaForceGCDiagnosticsRunner.applyPatchAndLog())
                    } label: {
                        Label(String(localized: "应用九键兼容补丁并复查"), systemImage: "wrench.and.screwdriver")
                    }

                    if let forceGCCheckHeadline {
                        Text(forceGCCheckHeadline)
                            .font(.subheadline)
                            .foregroundStyle(advancedHeadlineColor(forceGCCheckHeadline))
                    }
                    ForEach(forceGCCheckLines, id: \.self) { line in
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            } label: {
                Label(String(localized: "高级"), systemImage: "wrench.and.screwdriver")
            }
        } footer: {
            Text(
                String(localized: "读取源文件与 build/t9.schema.yaml。源干净但编译产物仍含 force_gc 时，应用补丁后请完整部署并重开键盘。")
            )
        }
    }

    private func advancedHeadlineColor(_ headline: String) -> Color {
        if headline.contains(String(localized: "仍注册"))
            || headline.contains(String(localized: "失败"))
            || headline.contains(String(localized: "请完整部署"))
        {
            return .orange
        }
        return .secondary
    }

    private func present(diagnostic: T9SchemaForceGCDiagnostic) {
        forceGCCheckLines = diagnostic.userFacingLines
        if !diagnostic.appGroupAvailable {
            forceGCCheckHeadline = String(localized: "App Group 不可用")
        } else if !diagnostic.schemaExists {
            forceGCCheckHeadline = String(localized: "未找到 t9.schema.yaml")
        } else if diagnostic.forceGCTranslatorPresent {
            forceGCCheckHeadline = String(localized: "源文件仍注册 force_gc")
        } else if diagnostic.compiledForceGCTranslatorPresent {
            forceGCCheckHeadline = String(localized: "源已干净，但编译产物仍含 force_gc — 请完整部署")
        } else if diagnostic.runtimeLikelyClean {
            forceGCCheckHeadline = String(localized: "源与编译产物均无 force_gc")
        } else {
            forceGCCheckHeadline = String(localized: "源文件未注册 force_gc")
        }
    }
}

// MARK: - Category catalog

enum DiagnosticsCategoryCatalog {
    struct Item: Identifiable {
        let id: String
        let icon: String
        let name: String
        let description: String
    }

    static let items: [Item] = [
        .init(
            id: "perf", icon: "gauge.with.dots.needle.33percent", name: String(localized: "性能"),
            description: String(localized: "按键延迟、渲染耗时")),
        .init(
            id: "disp", icon: "rectangle.on.rectangle", name: String(localized: "画面"),
            description: String(localized: "布局尺寸、淡入动画、候选栏刷新")),
        .init(
            id: "engine", icon: "gearshape.2", name: String(localized: "引擎"),
            description: String(localized: "RIME 处理、候选生成")),
        .init(
            id: "config", icon: "doc.text", name: String(localized: "配置"),
            description: String(localized: "YAML 生成、OpenCC")),
        .init(
            id: "deploy", icon: "arrow.down.circle", name: String(localized: "部署"),
            description: String(localized: "词库编译、配置部署")),
        .init(
            id: "gen", icon: "text.alignleft", name: String(localized: "通用"),
            description: String(localized: "生命周期、状态切换")),
    ]

    static func loadEnabledMap() -> [String: Bool] {
        let defaults = UserDefaults(suiteName: universeAppGroupID)
        var map: [String: Bool] = [:]
        for item in items {
            let key = "log_category_\(item.id)"
            if defaults?.object(forKey: key) == nil {
                map[item.id] = true
            } else {
                map[item.id] = defaults?.bool(forKey: key) ?? true
            }
        }
        return map
    }
}

#Preview {
    NavigationStack {
        DiagnosticsSettingsView(notificationSettings: previewNotificationSettings())
    }
}

@MainActor
private func previewNotificationSettings() -> AppNotificationSettingsModel {
    let defaults =
        UserDefaults(suiteName: "diagnostics-notification-preview-\(UUID().uuidString)")
        ?? .standard
    return AppNotificationSettingsModel(
        defaults: defaults,
        diagnosticsDefaults: defaults,
        client: DiagnosticsNotificationPreviewClient()
    )
}

@MainActor
private final class DiagnosticsNotificationPreviewClient: AppNotificationClient {
    func authorizationStatus() async -> AppNotificationAuthorizationStatus { .authorized }
    func requestAuthorization() async throws -> Bool { true }
    func schedule(_ request: AppLocalNotificationRequest) async throws {}
    func cancelPendingNotification(identifier: String) async {}
}
