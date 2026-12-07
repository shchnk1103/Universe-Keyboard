import KeyboardCore
import SwiftUI

enum KeyboardLayoutSettingsCopy {
    static func schemeSubtitle(name: String) -> String {
        name.isEmpty ? String(localized: "未命名方案") : name
    }
}

struct TwentySixKeyNumberPadSettingsRow: View {
    @AppStorage private var enabled: Bool

    init(defaults: UserDefaults? = UserDefaults(suiteName: "group.com.DoubleShy0N.Universe-Keyboard")) {
        _enabled = AppStorage(
            wrappedValue: false, KeyboardInputSettingsKey.twentySixKeyNumberPadEnabled, store: defaults)
    }

    var body: some View {
        ToggleRow(
            title: String(localized: "26 键使用九宫格数字键盘"),
            description: String(localized: "在全键盘中使用九宫格数字键盘。"),
            isOn: $enabled
        )
    }
}

/// PB-017 PR-3：双拼键帽副标开关（绑定 `KeyboardLayoutSettingsKey.shuangpinSublegendEnabled`，
/// 默认开启；仅双拼方案激活时实际生效，键帽副标由扩展端 `cachedShuangpinSublegendEnabled` 消费）。
struct ShuangpinSublegendSettingsRow: View {
    @AppStorage private var enabled: Bool

    init(defaults: UserDefaults? = UserDefaults(suiteName: "group.com.DoubleShy0N.Universe-Keyboard")) {
        _enabled = AppStorage(
            wrappedValue: true, KeyboardLayoutSettingsKey.shuangpinSublegendEnabled, store: defaults)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ToggleRow(
                title: String(localized: "显示双拼键帽副标"),
                description: String(localized: "双拼方案下在键帽下方显示对应的全拼韵母副标，帮助熟悉双拼键位映射。"),
                isOn: $enabled
            )
            // PB-017-SHUANGPIN-INPUT-FIX-001：该开关仅影响键帽显示，不切换输入方案
            // （实际方案切换在 26 键方案槽），补充生效范围说明避免误读。
            Text(String(localized: "仅在 26 键键盘且已切换为双拼方案时生效，九宫格或全拼下不显示。"))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// Settings surface for 26-key / Chinese nine-key layout selection.
///
/// WeChat-style side-by-side “主键盘” chooser: equal-size previews, radio under each,
/// accent selection ring. Key silhouettes mirror Extension chrome (placeholder fills only).
struct KeyboardLayoutSettingsView: View {
    @Bindable var rimeStore: RimeSettingsStore
    /// Search deep link target (`layout.t9Numbers` / `layout.shuangpin`).
    var anchor: String? = nil

    @State private var selectedLayout: KeyboardLayoutStyle = .twentySixKey
    @State private var selectedTwentySixSchemeID = ""
    @State private var selectedNineKeySchemeID = "t9"
    @State private var switchingSchemeID: String?
    @State private var isBusy = false
    @State private var presentedLicense: PresentedSchemeLicense?
    @State private var pendingNineKeyAfterInstall = false

    /// Shared preview frame so both boards match width & height.
    private let previewSize = CGSize(width: 148, height: 112)

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section {
                    mainKeyboardChooser
                } header: {
                    Text(String(localized: "主键盘"))
                } footer: {
                    Text(
                        String(
                            localized:
                                "选择主键盘外形后，下方只显示该布局使用的输入方案。九宫格列出已安装家族的九键方案；启用前会检查安装与部署。全键盘方案与九键方案互相独立。英文与自动英文在九键偏好下仍用 26 键。"
                        ))
                }

                Section {
                    TwentySixKeyNumberPadSettingsRow()
                        .id("layout.t9Numbers")
                }

                Section {
                    ShuangpinSublegendSettingsRow()
                        .id("layout.shuangpin")
                } header: {
                    Text(String(localized: "双拼键帽"))
                } footer: {
                    Text(String(localized: "选择双拼方案（小鹤双拼 / 自然码双拼）后，键帽下方会显示对应的全拼韵母副标；关闭后仅显示主字符。"))
                }

                // PB-015 PR-4（M2）：键盘高度 / 候选字大小 Entry 已迁入「显示与外观」页；
                // PB-015 SETTINGS-POLISH §1：字符键样式 Entry 亦迁入「显示与外观」页。
                // 下方方案槽切换链留在本页（设计 r2 §2 定稿）。

                // Only show the scheme picker for the layout currently selected as 主键盘.
                // Showing both slots at once misleads when 26-key is 万象 (no nine-key pack)
                // while nine-key still uses fog T9 independently.
                if selectedLayout == .twentySixKey {
                    Section {
                        ForEach(rimeStore.twentySixKeySchemeChoices) { schema in
                            schemeRow(
                                title: schema.name,
                                subtitle: KeyboardLayoutSettingsCopy.schemeSubtitle(name: schema.name),
                                schemeID: schema.schemaID,
                                isSelected: selectedTwentySixSchemeID == schema.schemaID
                            ) {
                                Task { await switchTwentySixKeyScheme(schema.schemaID) }
                            }
                        }
                    } header: {
                        Text(String(localized: "输入方案"))
                    } footer: {
                        Text(String(localized: "仅作用于全键盘中文。切换到九宫格时使用已安装的九键方案，与这里选择的全键盘方案互相独立。"))
                    }
                } else {
                    Section {
                        if rimeStore.nineKeySchemeChoices.isEmpty {
                            Text(String(localized: "九键方案尚未安装。请先安装带九键方案的家族；启用时会自动准备并验证。"))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(rimeStore.nineKeySchemeChoices, id: \.id) { row in
                                schemeRow(
                                    title: row.name,
                                    subtitle: KeyboardLayoutSettingsCopy.schemeSubtitle(name: row.name),
                                    schemeID: row.id,
                                    isSelected: selectedNineKeySchemeID == row.id
                                ) {
                                    Task { await switchNineKeyScheme(id: row.id, name: row.name) }
                                }
                            }
                        }
                    } header: {
                        Text(String(localized: "输入方案"))
                    } footer: {
                        Text(String(localized: "九宫格中文使用下方已安装的九键方案。目标已就绪时只切换九键绑定；未就绪时走启用流程。失败时保持全键盘。"))
                    }
                }

                if isBusy {
                    Section {
                        LoadingStateView(message: String(localized: "正在处理…"), font: .body)
                    }
                }
            }
            .navigationTitle(String(localized: "键盘布局"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                reload()
                if let anchor { proxy.scrollTo(anchor, anchor: .top) }
            }
            .onDisappear { switchingSchemeID = nil }
            .disabled(isBusy)
            .animation(.easeInOut(duration: 0.2), value: switchingSchemeID)
        }
        .sheet(item: $presentedLicense) { presentation in
            SchemeLicenseView(
                license: presentation.license,
                acceptTitle: SchemeLicenseDownloadCopy.agreeAndDownload,
                acceptSystemImage: "arrow.down.to.line"
            ) {
                pendingNineKeyAfterInstall = true
                for effect in SchemeLicenseDownloadFlow.effects(
                    for: .agreeToFirstDownload(
                        entryPoint: .nineKeyInstall,
                        schemaID: presentation.schemaID
                    )
                ) {
                    switch effect {
                    case .acceptLicense(_, let schemaID):
                        rimeStore.acceptLicense(for: schemaID)
                    case .startDownload(_, let schemaID):
                        rimeStore.startDownload(schemaID: schemaID)
                    default:
                        assertionFailure("Download confirmation emitted an unexpected effect")
                    }
                }
            }
        }
        .onChange(of: rimeStore.downloadState) { _, newValue in
            guard pendingNineKeyAfterInstall else { return }
            switch newValue {
            case .completed:
                pendingNineKeyAfterInstall = false
                Task { await enableNineKey() }
            case .failed:
                guard let message = rimeStore.downloadState.failureMessage(for: "rime_ice") else {
                    break
                }
                pendingNineKeyAfterInstall = false
                rimeStore.presentLayoutToast(String(localized: "安装失败：\(message)。已保持原布局。"), succeeded: false)
            default:
                break
            }
        }
    }

    /// Full keyboard left · nine-key right (product preference); equal frames.
    private var mainKeyboardChooser: some View {
        HStack(alignment: .top, spacing: 14) {
            layoutOption(
                style: .twentySixKey,
                title: String(localized: "全键盘拼音"),
                accessibilityHint: String(localized: "标准 26 键全键盘布局")
            ) {
                TwentySixKeyThumbnail(isSelected: selectedLayout == .twentySixKey)
                    .frame(width: previewSize.width, height: previewSize.height)
            }

            layoutOption(
                style: .nineKey,
                title: String(localized: "九宫格拼音"),
                accessibilityHint: String(localized: "中文使用九键，英文仍使用全键盘")
            ) {
                NineKeyThumbnail(isSelected: selectedLayout == .nineKey)
                    .frame(width: previewSize.width, height: previewSize.height)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
    }

    private func layoutOption<Thumb: View>(
        style: KeyboardLayoutStyle,
        title: String,
        accessibilityHint: String,
        @ViewBuilder thumbnail: () -> Thumb
    ) -> some View {
        let isSelected = selectedLayout == style
        return Button {
            Task { await select(style) }
        } label: {
            VStack(spacing: 10) {
                thumbnail()
                    .accessibilityHidden(true)

                HStack(spacing: 6) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.body.weight(.medium))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .symbolRenderingMode(.hierarchical)

                    Text(title)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(switchingSchemeID != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? String(localized: "已选择") : String(localized: "未选择"))
        .accessibilityHint(accessibilityHint)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    private func schemeRow(
        title: String,
        subtitle: String,
        schemeID: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let isSwitching = switchingSchemeID == schemeID
        let isDimmed = switchingSchemeID != nil && !isSwitching
        return Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(isSwitching ? String(localized: "正在切换…") : subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isSwitching {
                    ProgressView()
                } else if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(switchingSchemeID != nil)
        .opacity(isDimmed ? 0.45 : 1)
        .listRowBackground(
            isSwitching ? Color.accentColor.opacity(0.12) : nil
        )
        .accessibilityLabel(title)
        .accessibilityValue(
            isSwitching ? String(localized: "正在切换") : (isSelected ? String(localized: "已选择") : String(localized: "未选择"))
        )
    }

    private func reload() {
        rimeStore.ensureLayoutSchemeBindingsMigrated()
        selectedLayout = rimeStore.layoutStyle
        selectedTwentySixSchemeID = rimeStore.schemeBinding26
        selectedNineKeySchemeID = rimeStore.displayedNineKeySchemeID
    }

    @MainActor
    private func switchTwentySixKeyScheme(_ schemaID: String) async {
        guard switchingSchemeID == nil else { return }
        switchingSchemeID = schemaID
        await rimeStore.setSchemeBinding26(schemaID)
        switchingSchemeID = nil
        reload()
    }

    @MainActor
    private func switchNineKeyScheme(id: String, name: String) async {
        guard switchingSchemeID == nil else { return }
        switchingSchemeID = id
        let failure = await rimeStore.selectNineKeyScheme(id)
        switchingSchemeID = nil
        reload()
        if let failure {
            rimeStore.presentLayoutToast(failure, succeeded: false)
        } else {
            rimeStore.presentLayoutToast(String(localized: "已切换为") + name, succeeded: true)
        }
    }

    @MainActor
    private func select(_ style: KeyboardLayoutStyle) async {
        switch style {
        case .twentySixKey:
            rimeStore.selectTwentySixKeyLayout()
            reload()
            rimeStore.presentLayoutToast(String(localized: "已切换为全键盘拼音"), succeeded: true)
        case .nineKey:
            await enableNineKey()
        }
    }

    @MainActor
    private func enableNineKey() async {
        switch rimeStore.nineKeyLayoutEntry() {
        case .persistLayoutKeepingBinding:
            rimeStore.persistNineKeyLayoutKeepingBinding()
            reload()
            rimeStore.presentLayoutToast(String(localized: "已启用九宫格拼音"), succeeded: true)
            return
        case .enableInstalledScheme(let schemeID):
            isBusy = true
            let failure = await rimeStore.enableNineKeyLayout(schemeID: schemeID)
            isBusy = false
            reload()
            if let failure {
                rimeStore.presentLayoutToast(failure, succeeded: false)
            } else {
                rimeStore.presentLayoutToast(String(localized: "九宫格拼音已启用"), succeeded: true)
            }
            return
        case .existingFogFlow:
            break
        }

        let route = SchemeLicenseDownloadFlow.nineKeyRoute(
            readinessMatched: rimeStore.t9ReadinessMatched,
            resourcesExist: rimeStore.rimeIceInstalledFilesExist,
            licenseAccepted: rimeStore.licenseAccepted(for: "rime_ice")
        )

        if route == .alreadyReady {
            rimeStore.persistNineKeyLayoutWhenReady()
            reload()
            rimeStore.presentLayoutToast(String(localized: "已启用九宫格拼音"), succeeded: true)
            return
        }

        if case .presentLicense = route {
            guard let schema = rimeStore.schemas.first(where: { $0.schemaID == "rime_ice" }),
                let license = schema.licenseDescriptor
            else {
                return
            }
            for effect in SchemeLicenseDownloadFlow.effects(
                for: .requestFirstDownload(entryPoint: .nineKeyInstall, schemaID: schema.schemaID)
            ) {
                guard case .presentLicense(_, let schemaID) = effect else {
                    assertionFailure("First-download request emitted an unexpected effect")
                    continue
                }
                presentedLicense = PresentedSchemeLicense(schemaID: schemaID, license: license)
            }
            return
        }

        isBusy = true
        // Deploy progress is covered by the global deployment toast when active.
        let failure = await rimeStore.enableNineKeyLayout()
        isBusy = false
        reload()
        if let failure {
            rimeStore.presentLayoutToast(failure, succeeded: false)
        } else {
            rimeStore.presentLayoutToast(String(localized: "九宫格拼音已启用"), succeeded: true)
        }
    }
}

// MARK: - Preview palette (system semantic ≈ Extension character/function keys)

private enum LayoutPreviewPalette {
    static var board: Color { Color(.systemGray5).opacity(0.55) }
    static var characterKey: Color { Color(.systemGray4) }
    static var functionKey: Color { Color(.systemGray3) }
    static var keyCorner: CGFloat { 3.5 }
    static var boardCorner: CGFloat { 10 }
    static var selectedStroke: CGFloat { 2 }
    static var keySpacing: CGFloat { 2.5 }
    static var rowSpacing: CGFloat { 3 }
}

// MARK: - 26-key silhouette (matches QWERTY row rhythm)

private struct TwentySixKeyThumbnail: View {
    var isSelected: Bool

    var body: some View {
        VStack(spacing: LayoutPreviewPalette.rowSpacing) {
            // Number/letter top row — 10 equal keys
            equalRow(count: 10, height: 13, style: .character)
            // Second letter row — 9 keys, inset like native QWERTY
            equalRow(count: 9, height: 13, style: .character)
                .padding(.horizontal, 7)
            // Shift · 7 letters · Delete
            HStack(spacing: LayoutPreviewPalette.keySpacing) {
                key(.function, width: 17, height: 13)
                equalRow(count: 7, height: 13, style: .character)
                key(.function, width: 17, height: 13)
            }
            // 123 · globe · space · 中英 · return
            HStack(spacing: LayoutPreviewPalette.keySpacing) {
                key(.function, width: 20, height: 14)
                key(.function, width: 14, height: 14)
                key(.character, height: 14)
                    .frame(maxWidth: .infinity)
                key(.function, width: 18, height: 14)
                key(.returnKey, width: 24, height: 14)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LayoutPreviewPalette.board,
            in: RoundedRectangle(cornerRadius: LayoutPreviewPalette.boardCorner, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: LayoutPreviewPalette.boardCorner, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : Color.clear,
                    lineWidth: LayoutPreviewPalette.selectedStroke
                )
        }
    }

    private enum KeyKind { case character, function, returnKey }

    private func equalRow(count: Int, height: CGFloat, style: KeyKind) -> some View {
        HStack(spacing: LayoutPreviewPalette.keySpacing) {
            ForEach(0..<count, id: \.self) { _ in
                key(style, height: height)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func key(_ kind: KeyKind, width: CGFloat? = nil, height: CGFloat) -> some View {
        let fill: Color = {
            switch kind {
            case .character: return LayoutPreviewPalette.characterKey
            case .function, .returnKey: return LayoutPreviewPalette.functionKey
            }
        }()
        return RoundedRectangle(cornerRadius: LayoutPreviewPalette.keyCorner, style: .continuous)
            .fill(fill)
            .frame(width: width, height: height)
    }
}

// MARK: - Nine-key silhouette (left 4-col pad + right function column + tall return)

/// Mirrors Extension `makeT9NineKeyChrome` structure without glyphs:
/// ```
/// [f][c][c][c] | [del]
/// [f][c][c][c] | [kao]
/// [f][c][c][c] | ┌───┐
/// [f][f][  sp ] | │ret│
/// ```
private struct NineKeyThumbnail: View {
    var isSelected: Bool

    private let letterH: CGFloat = 15
    private let bottomH: CGFloat = 13
    private let gap = LayoutPreviewPalette.rowSpacing
    private let colGap = LayoutPreviewPalette.keySpacing

    var body: some View {
        GeometryReader { geo in
            let rightW = max(16, (geo.size.width - 16) * 0.18)
            let leftW = geo.size.width - 16 - rightW - colGap
            let padH = letterH * 3 + gap * 2
            let returnH = letterH + gap + bottomH

            HStack(alignment: .top, spacing: colGap) {
                // Left: 4×3 main pad + bottom utility
                VStack(spacing: gap) {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: colGap) {
                            // Col0 function (123 / #+= / 中)
                            keyBlock(
                                fill: LayoutPreviewPalette.functionKey,
                                height: letterH
                            )
                            // Col1–3 character/letter groups
                            ForEach(0..<3, id: \.self) { _ in
                                keyBlock(
                                    fill: LayoutPreviewPalette.characterKey,
                                    height: letterH
                                )
                            }
                        }
                        .frame(width: leftW)
                    }

                    // Bottom: emoji · 选拼音 · space (1+1+2 of 4 cols)
                    HStack(spacing: colGap) {
                        keyBlock(fill: LayoutPreviewPalette.functionKey, height: bottomH)
                            .frame(width: (leftW - colGap * 3) / 4)
                        keyBlock(fill: LayoutPreviewPalette.functionKey, height: bottomH)
                            .frame(width: (leftW - colGap * 3) / 4)
                        keyBlock(fill: LayoutPreviewPalette.characterKey, height: bottomH)
                            .frame(maxWidth: .infinity)
                    }
                    .frame(width: leftW)
                }

                // Right: delete · 颜表情 · tall return
                VStack(spacing: gap) {
                    keyBlock(fill: LayoutPreviewPalette.functionKey, height: letterH)
                        .frame(width: rightW)
                    keyBlock(fill: LayoutPreviewPalette.functionKey, height: letterH)
                        .frame(width: rightW)
                    keyBlock(fill: LayoutPreviewPalette.functionKey, height: returnH)
                        .frame(width: rightW)
                }
                .frame(height: padH + gap + bottomH, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .padding(8)
        }
        .background(
            LayoutPreviewPalette.board,
            in: RoundedRectangle(cornerRadius: LayoutPreviewPalette.boardCorner, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: LayoutPreviewPalette.boardCorner, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : Color.clear,
                    lineWidth: LayoutPreviewPalette.selectedStroke
                )
        }
    }

    private func keyBlock(fill: Color, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: LayoutPreviewPalette.keyCorner, style: .continuous)
            .fill(fill)
            .frame(maxWidth: .infinity)
            .frame(height: height)
    }
}
