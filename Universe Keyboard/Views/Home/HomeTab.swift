import KeyboardCore
import SwiftUI

struct HomeTab: View {
    @Bindable var rimeStore: RimeSettingsStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    /// 只作为「用户拨动开关后重绘」的触发器；生效值仍由共用的三态求值决定。
    @AppStorage(SeasonalTheme.storageKey, store: UserDefaults(suiteName: universeAppGroupID))
    private var seasonalStored = false

    /// 节日色是否生效（用户选择优先于北京时间窗口；窗口不写存储）。
    private var seasonalActive: Bool {
        _ = seasonalStored
        return AppSeasonalPreference.isActive()
    }
    @State private var model = TypingIntelligenceViewModel()
    /// One-shot staggered entrance for home cards (kept for the view lifetime).
    @State private var todayCardVisible = false
    @State private var keyboardCardVisible = false
    @State private var didPlayEntrance = false

    @AppStorage(
        KeyboardLayoutSettingsKey.layoutStyle,
        store: UserDefaults(suiteName: universeAppGroupID)
    )
    private var layoutStyleRaw = KeyboardLayoutStyle.twentySixKey.rawValue

    @AppStorage("rime_deployed", store: UserDefaults(suiteName: universeAppGroupID))
    private var rimeDeployed = false
    /// Home 卡片按当前清单进度判断展示（PB-020 后不再驱动 TipKit tip）。
    @AppStorage("activation_keyboard_added_affirmed")
    private var keyboardAddedAffirmed = false
    @AppStorage("activation_full_access_affirmed")
    private var fullAccessAffirmed = false
    @AppStorage("activation_first_input_affirmed")
    private var firstInputAffirmed = false
    @AppStorage("activation_shared_data_unavailable")
    private var sharedDataUnavailable = false

    private var homeActivationChecklist: ActivationChecklistState {
        let fullAccess: ActivationChecklistState.FullAccessPresentation = {
            if sharedDataUnavailable { return .sharedDataUnavailable }
            if fullAccessAffirmed { return .userAffirmed }
            return .unknown
        }()
        let activeInstalled =
            rimeStore.schemas.first(where: { $0.schemaID == rimeStore.activeSchemaID })?.installed
            ?? (rimeStore.activeSchemaID == ActivationChecklistState.builtinSchemaID)
        return ActivationChecklistState(
            keyboardAddedAffirmed: keyboardAddedAffirmed,
            fullAccess: fullAccess,
            activeSchemaID: rimeStore.activeSchemaID,
            activeSchemaInstalled: activeInstalled,
            rimeDeployed: rimeDeployed,
            isDeploying: false,
            deploymentFailed: false,
            firstInputAffirmed: firstInputAffirmed
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppSpacing.section) {
                    todaySection
                        .appCardEntrance(isVisible: todayCardVisible, reduceMotion: reduceMotion)
                    keyboardStatusSection
                        .appCardEntrance(isVisible: keyboardCardVisible, reduceMotion: reduceMotion)
                }
                .padding(.horizontal, AppSpacing.screen)
                .padding(.vertical, AppSpacing.screen)
            }
            // 批二：节日开启时首页换纸感米白 / 深松绿底，卡片浮在其上；
            // 关闭时保持原生分组背景，不留任何节日色。
            .background(
                seasonalActive
                    ? AppSeasonalToken.color(.appBackground, scheme: colorScheme)
                    : Color(.systemGroupedBackground)
            )
            .navigationTitle(String(localized: "首页"))
            .onAppear {
                model.reload()
                rimeStore.load()
                playEntranceIfNeeded()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                model.reload()
                rimeStore.load()
            }
        }
    }

    private func playEntranceIfNeeded() {
        guard !didPlayEntrance else { return }
        didPlayEntrance = true
        if reduceMotion {
            todayCardVisible = true
            keyboardCardVisible = true
            return
        }
        withAnimation(AppMotion.entranceAnimation) {
            todayCardVisible = true
        }
        withAnimation(AppMotion.entranceAnimation.delay(AppMotion.entranceStagger)) {
            keyboardCardVisible = true
        }
    }

    // MARK: - Today

    private var todaySection: some View {
        NavigationLink {
            TypingIntelligenceView()
        } label: {
            AppCard(
                horizontalPadding: AppSpacing.cardComfort,
                verticalPadding: AppSpacing.cardComfort
            ) {
                VStack(alignment: .leading, spacing: AppSpacing.screen) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(String(localized: "今日输入"))
                                    .font(.title3.weight(.semibold))
                                streakIndicator
                            }
                            Text(statusCaption)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .contentTransition(.opacity)
                                .animation(AppMotion.statusAnimation, value: statusCaption)
                        }
                        Spacer(minLength: AppSpacing.row)
                        AppIconTile(
                            systemImage: "text.cursor",
                            size: AppIconSize.large,
                            cornerRadius: AppRadius.iconTileLarge,
                            symbolPointSize: AppIconSize.largeSymbol
                        )
                    }

                    if isStatisticsAvailable {
                        HStack(alignment: .lastTextBaseline, spacing: 6) {
                            Text(model.todayCounts.committedGraphemeCount.formatted())
                                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .contentTransition(.numericText())
                                .animation(
                                    AppMotion.statusAnimation,
                                    value: model.todayCounts.committedGraphemeCount
                                )
                            Text(String(localized: "字符"))
                                .font(.body)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(String(localized: "今日已输入 \(model.todayCounts.committedGraphemeCount) 个字符"))
                    } else {
                        Text(todayUnavailableValue)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .contentTransition(.opacity)
                            .animation(AppMotion.statusAnimation, value: todayUnavailableValue)
                    }

                    HStack(spacing: 0) {
                        MetricCell(
                            value: model.todayCounts.cjkCharacterCount.formatted(),
                            label: String(localized: "中文"),
                            valueFont: .title3.weight(.semibold).monospacedDigit(),
                            valueColor: isStatisticsAvailable ? .primary : .secondary,
                            labelFont: .subheadline
                        )
                        metricDivider
                        MetricCell(
                            value: model.todayCounts.latinLetterCount.formatted(),
                            label: String(localized: "字母"),
                            valueFont: .title3.weight(.semibold).monospacedDigit(),
                            valueColor: isStatisticsAvailable ? .primary : .secondary,
                            labelFont: .subheadline
                        )
                        metricDivider
                        MetricCell(
                            value: model.todayCounts.emojiCount.formatted(),
                            label: "Emoji",
                            valueFont: .title3.weight(.semibold).monospacedDigit(),
                            valueColor: isStatisticsAvailable ? .primary : .secondary,
                            labelFont: .subheadline
                        )
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityHint(String(localized: "打开本地输入统计、字符构成与数据管理"))
        .overlay(alignment: .topTrailing) {
            if seasonalActive {
                // Phase A：不新增图片资源，用系统雪花；每屏区域只此一个。
                Image(systemName: "snowflake")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(
                        AppSeasonalToken.decoration(scheme: colorScheme)
                            .opacity(SeasonalTheme.Budget.appDecoration)
                    )
                    .padding(AppSpacing.row)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: - Keyboard status

    private var keyboardStatusSection: some View {
        AppCard(
            horizontalPadding: AppSpacing.cardComfort,
            verticalPadding: AppSpacing.cardComfort
        ) {
            VStack(alignment: .leading, spacing: AppSpacing.card) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(localized: "键盘与方案"))
                            .font(.title3.weight(.semibold))
                        Text(keyboardStatusCaption)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                            .animation(AppMotion.statusAnimation, value: keyboardStatusCaption)
                    }
                    Spacer(minLength: AppSpacing.row)
                    AppIconTile(
                        systemImage: "keyboard",
                        size: AppIconSize.large,
                        cornerRadius: AppRadius.iconTileLarge,
                        symbolPointSize: AppIconSize.largeSymbol
                    )
                }

                VStack(spacing: 0) {
                    statusNavigationRow(
                        systemImage: layoutRowIcon,
                        title: String(localized: "键盘布局"),
                        value: layoutTitle,
                        accessibilityHint: String(localized: "打开键盘布局设置")
                    ) {
                        KeyboardLayoutSettingsView(rimeStore: rimeStore)
                    }

                    rowDivider

                    statusNavigationRow(
                        systemImage: "character.book.closed.zh",
                        title: String(localized: "输入方案"),
                        value: schemaDisplayName,
                        accessibilityHint: String(localized: "打开 RIME 方案设置")
                    ) {
                        RimeSettingsView(store: rimeStore)
                    }

                    rowDivider

                    statusNavigationRow(
                        systemImage: resourceRowIcon,
                        title: String(localized: "资源状态"),
                        value: resourceStatusTitle,
                        accessibilityHint: String(localized: "打开 RIME 方案与部署")
                    ) {
                        RimeSettingsView(store: rimeStore)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func statusNavigationRow<Destination: View>(
        systemImage: String,
        title: String,
        value: String,
        accessibilityHint: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: AppSpacing.row) {
                AppIconTile(
                    systemImage: systemImage,
                    size: AppIconSize.standard,
                    cornerRadius: AppRadius.control,
                    symbolPointSize: 15
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(value)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                        .animation(AppMotion.statusAnimation, value: value)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityHint(accessibilityHint)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1)
            .padding(.leading, 42)
    }

    // MARK: - Today helpers

    private var metricDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(width: 1, height: 40)
            .padding(.horizontal, 4)
    }

    private var isStatisticsAvailable: Bool {
        model.isEnabled && model.storeIssueDescription == nil
    }

    private var hasInputToday: Bool {
        isStatisticsAvailable && model.todayCounts.committedGraphemeCount > 0
    }

    private var displayedStreak: Int {
        isStatisticsAvailable ? model.homeStreak : 0
    }

    private var todayUnavailableValue: String {
        model.isEnabled ? String(localized: "暂不可用") : String(localized: "未开启")
    }

    private var statusCaption: String {
        if !model.isEnabled {
            return String(localized: "本地统计未开启。需要时在输入洞察里打开即可。")
        }
        if model.storeIssueDescription != nil {
            return String(localized: "暂时读不到统计，稍后再看也没关系。")
        }
        let count = model.todayCounts.committedGraphemeCount
        if count == 0 {
            return String(localized: "今天还没输入，打开键盘写一句就好。")
        }
        return String(localized: "今天写了 \(count.formatted()) 个字符，慢慢来也很好。")
    }

    private var streakIndicator: some View {
        HStack(spacing: 3) {
            Image(systemName: "flame.fill")
                .modifier(StreakFlameBounce(isActive: hasInputToday, reduceMotion: reduceMotion))
                // 只给图标上季节色；文字保持原有 .orange / .secondary，绝不染文字。
                .foregroundStyle(
                    seasonalActive
                        ? AppSeasonalToken.accent(scheme: colorScheme)
                        : (hasInputToday ? Color.orange : Color.secondary)
                )
            Text(displayedStreak.formatted())
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(AppMotion.statusAnimation, value: displayedStreak)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(hasInputToday ? .orange : .secondary)
        .animation(
            reduceMotion ? .linear(duration: 0) : .spring(duration: 0.32, bounce: 0.25),
            value: hasInputToday
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            hasInputToday
                ? String(localized: "连续记录 \(displayedStreak) 天")
                : String(localized: "今天尚未输入，连续记录 \(displayedStreak) 天")
        )
    }

    // MARK: - Keyboard status helpers

    private var resolvedLayout: KeyboardLayoutStyle {
        KeyboardLayoutStyle.resolve(layoutStyleRaw)
    }

    private var layoutTitle: String {
        switch resolvedLayout {
        case .twentySixKey: return String(localized: "全键盘拼音")
        case .nineKey: return String(localized: "九宫格拼音")
        }
    }

    private var layoutRowIcon: String {
        switch resolvedLayout {
        case .twentySixKey: return "keyboard"
        case .nineKey: return "square.grid.3x3.fill"
        }
    }

    private var schemaDisplayName: String {
        let id = rimeStore.activeSchemaID
        if let name = rimeStore.schemas.first(where: { $0.schemaID == id })?.name {
            return name
        }
        switch id {
        case "rime_ice": return String(localized: "雾凇拼音")
        case "luna_pinyin": return String(localized: "朙月拼音")
        default: return id
        }
    }

    private var resourceStatusTitle: String {
        switch rimeStore.deploymentState {
        case .triggered, .deploying:
            return String(localized: "准备中")
        case .failed:
            return String(localized: "需要重试")
        case .needsDeploy:
            return String(localized: "待应用")
        case .deployed:
            return String(localized: "已就绪")
        case .idle:
            return rimeDeployed ? String(localized: "已就绪") : String(localized: "待部署")
        }
    }

    private var resourceRowIcon: String {
        switch rimeStore.deploymentState {
        case .triggered, .deploying:
            return "arrow.triangle.2.circlepath"
        case .failed:
            return "exclamationmark.triangle"
        case .needsDeploy:
            return "clock"
        case .deployed:
            return "checkmark.circle"
        case .idle:
            return rimeDeployed ? "checkmark.circle" : "tray.and.arrow.down"
        }
    }

    private var keyboardStatusCaption: String {
        switch rimeStore.deploymentState {
        case .triggered, .deploying:
            return String(localized: "正在准备方案资源，稍等片刻就好。")
        case .failed:
            return String(localized: "上次部署没有完成，去方案设置里重试一下。")
        case .needsDeploy:
            return String(localized: "设置有更新，到方案页应用后就会生效。")
        case .deployed:
            return layoutReadyCaption
        case .idle:
            if rimeDeployed {
                return layoutReadyCaption
            }
            return String(localized: "方案资源还没就绪，去设置里部署一下就好。")
        }
    }

    private var layoutReadyCaption: String {
        switch resolvedLayout {
        case .nineKey:
            return String(localized: "当前是九宫格；英文场景仍会走全键盘。")
        case .twentySixKey:
            return String(localized: "布局和方案都准备好了，打开任意 App 就能用。")
        }
    }
}

/// Applies flame bounce only when motion is allowed.
private struct StreakFlameBounce: ViewModifier {
    let isActive: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.symbolEffect(.bounce, value: isActive)
        }
    }
}

#Preview {
    HomeTab(rimeStore: RimeSettingsStore())
}
