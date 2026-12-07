import SwiftUI
import UniformTypeIdentifiers

/// 云同步页的提醒文案与入口约束。
///
/// 通知中心的统一入口只在「通用 → 通知与提醒」，云同步页不再重复提供
/// 导航入口（避免同一处通知设置出现两个入口）。
enum RimeSyncSettingsCopy {
    /// 同步提醒开关标题（保留同步 Picker）。
    static let reminderTitle = String(localized: "同步完成时提醒")

    /// 提醒区段标题。
    static let reminderSectionTitle = String(localized: "通知与提醒")

    /// 页脚里指向通知总开关位置的说明。
    static let notificationCenterHint = String(localized: "通知总开关在 通用 → 通知与提醒。")

    /// 云同步页不提供的通知中心导航入口标题（迁移后不应出现）。
    static let removedNotificationCenterEntryTitle = String(localized: "管理所有通知与 App 内提示")
}

struct RimeSyncSettingsView: View {
    @Bindable var model: RimeSyncViewModel
    @Bindable var notificationSettings: AppNotificationSettingsModel
    @State private var showFolderPicker = false
    @State private var showRecoveryCodeImport = false
    @State private var showStandardRimeSyncConfirmation = false
    @State private var showDisconnectConfirmation = false
    @State private var showRemoteDeletionConfirmation = false

    var body: some View {
        Form {
            statusSection
            providerSection
            if model.provider == .localFolder {
                automaticSyncSection
            }
            if model.provider != .none {
                notificationSection
            }
            contentSection
            securitySection
            if model.provider != .none {
                managementSection
            }
        }
        .disabled(isSynchronizing)
        .navigationTitle(String(localized: "RIME 云同步"))
        .tint(.primary)
        .task {
            await notificationSettings.refreshAuthorizationStatus()
            await model.loadSecrets()
            #if DEBUG
                RimeSyncUITestFixture.applyStatusIfRequested(to: model)
            #endif
        }
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false,
            onCompletion: handleFolderSelection
        )
        .alert(String(localized: "同步 RIME 数据？"), isPresented: $showStandardRimeSyncConfirmation) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "开始同步")) {
                Task { await model.synchronizeAllNow() }
            }
        } message: {
            Text(
                String(
                    localized:
                        "这会先按 RIME 官方规则合并常用词快照、备份可移植 YAML/TXT，再同步 Universe 加密设置。请确认此时没有在使用键盘；标准 RIME 数据不由 Universe 端到端加密。完成后不会替你开启自动同步。"
                )
            )
        }
        .alert(String(localized: "断开同步？"), isPresented: $showDisconnectConfirmation) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "断开"), role: .destructive) {
                Task { await model.disconnect(deleteRemoteData: false) }
            }
        } message: {
            Text(String(localized: "本机将停止 Universe 私密设置同步。已生成的 RIME 标准同步目录和其他设备数据会保留。"))
        }
        .alert(String(localized: "删除云端同步数据？"), isPresented: $showRemoteDeletionConfirmation) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "删除并断开"), role: .destructive) {
                Task { await model.disconnect(deleteRemoteData: true) }
            }
        } message: {
            Text(String(localized: "这只会删除当前同步位置中的 universe-rime-sync 加密设置包，并清除本机同步密钥。RIME 标准同步目录和其他设备数据不会被删除。"))
        }
    }

    private var statusSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: model.statusSystemImage)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .frame(width: 30)

                VStack(alignment: .leading, spacing: 3) {
                    Text(statusTitle)
                        .font(.body.weight(.medium))
                    Text(model.statusText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if case .syncing(_) = model.status {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if model.isConfigured {
                AppActionButton(
                    title: String(localized: "立即同步"),
                    systemImage: "arrow.triangle.2.circlepath",
                    prominence: .primary
                ) {
                    if model.canSynchronizeStandardRimeData {
                        showStandardRimeSyncConfirmation = true
                    } else {
                        Task { await model.synchronizeAllNow() }
                    }
                }
                .disabled(isSynchronizing)
            } else if model.folderSelectionNeedsRepair {
                AppActionButton(
                    title: String(localized: "重新选择同步文件夹"),
                    systemImage: "folder.badge.questionmark",
                    prominence: .primary
                ) {
                    showFolderPicker = true
                }
            }
        } header: {
            Text(String(localized: "同步状态"))
        } footer: {
            Text(String(localized: "选择共享文件夹后，“立即同步”会先同步常用词，再同步 Universe 私密设置。键盘输入始终保持离线。"))
        }
    }

    private var automaticSyncSection: some View {
        Section {
            Toggle(
                String(localized: "自动同步"),
                isOn: Binding(
                    get: { model.automaticSyncEnabled },
                    set: { model.setAutomaticSyncEnabled($0) }
                )
            )
            .toggleStyle(.appSwitch)
            .disabled(!model.canEnableAutomaticStandardSync)

            // Always mounted when parent section is shown; dim when auto-sync off.
            Group {
                Toggle(
                    isOn: Binding(
                        get: { model.automaticStandardRimeDataEnabled },
                        set: { model.setAutomaticStandardRimeDataEnabled($0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "RIME 标准同步"))
                        Text(String(localized: "合并常用词和候选学习，并按 RIME 官方规则备份每台设备的配置。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.appSwitch)

                Toggle(
                    isOn: Binding(
                        get: { model.automaticPrivateSettingsEnabled },
                        set: { model.setAutomaticPrivateSettingsEnabled($0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "Universe 设置同步"))
                        Text(String(localized: "同步方案、候选数量、简繁、模糊音等 App 设置，并使用端到端加密。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.appSwitch)

                Picker(
                    String(localized: "同步间隔"),
                    selection: Binding(
                        get: { model.automaticSyncCadence },
                        set: { model.setAutomaticSyncCadence($0) }
                    )
                ) {
                    ForEach(RimeAutomaticSyncCadence.allCases) { cadence in
                        Text(cadence.title).tag(cadence)
                    }
                }
            }
            .disabled(!model.automaticSyncEnabled)
            .opacity(model.automaticSyncEnabled ? 1 : 0.48)

            if let notice = model.automaticSyncNotice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(String(localized: "自动同步"))
        } footer: {
            Text(
                String(
                    localized:
                        "\(model.automaticSyncScheduleText) 总开关关闭后，两项都不会自动运行；“立即同步”仍会完整同步两部分。同步间隔表示两次尝试之间至少等待多久，不保证固定时刻。RIME 标准同步会在键盘正在使用时跳过。"
                )
            )
        }
    }

    private var notificationSection: some View {
        Section {
            RimeSyncNotificationControls(
                model: notificationSettings,
                title: RimeSyncSettingsCopy.reminderTitle,
                detail: String(localized: "选择手动或自动同步时需要提醒你的内容。"),
                isSyncMethodConfigured: model.provider != .none
            )
        } header: {
            Text(RimeSyncSettingsCopy.reminderSectionTitle)
        } footer: {
            Text(
                notificationSettings.notificationsEnabled
                    ? String(
                        localized:
                            "这里与“设置 > 通知与提醒”使用同一个开关。App 在前台且操作状态提示已开启时，系统通知只进入通知中心，避免重复弹出。\(RimeSyncSettingsCopy.notificationCenterHint)"
                    )
                    : String(
                        localized:
                            "开启同步通知时会同时开启 App 通知总开关，并在需要时请求系统权限。自动同步开关与通知开关互不替代。\(RimeSyncSettingsCopy.notificationCenterHint)"
                    )
            )
        }
    }

    private var providerSection: some View {
        Section {
            Picker(String(localized: "同步方式"), selection: providerBinding) {
                ForEach(RimeSyncProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            }

            switch model.provider {
            case .none:
                Text(String(localized: "选择共享文件夹可启用与其他 RIME 输入法兼容的标准同步；WebDAV 只同步 Universe 私密设置。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .localFolder:
                HStack {
                    Label(localFolderTitle, systemImage: "folder.badge.gearshape")
                    Spacer()
                    Button(model.folderName == nil ? String(localized: "选择") : String(localized: "重新选择")) {
                        showFolderPicker = true
                    }
                }
                if let recoveryMessage = model.localFolderRecoveryMessage {
                    Text(recoveryMessage)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            case .webDAV:
                TextField(
                    String(localized: "服务器地址"), text: $model.webDAVURL, prompt: Text("https://example.com/dav/user")
                )
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                TextField(String(localized: "用户名"), text: $model.webDAVUsername)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(String(localized: "密码或应用专用密码"), text: $model.webDAVPassword)
                    .textContentType(.password)
                AppActionButton(title: String(localized: "保存 WebDAV 设置"), systemImage: "checkmark") {
                    Task { await model.saveWebDAVConfiguration() }
                }
            }
        } header: {
            Text(String(localized: "同步方式"))
        } footer: {
            Text(providerFooter)
        }
    }

    private var contentSection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        model.canSynchronizeStandardRimeData
                            ? String(localized: "RIME 标准资料") : String(localized: "Universe RIME 设置"))
                    Text(
                        model.canSynchronizeStandardRimeData
                            ? String(localized: "常用词快照、custom YAML/TXT 和方案选择")
                            : String(localized: "方案、候选数量、简繁、模糊音和高级输入")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }

            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "自定义配置文件"))
                    Text(
                        model.canSynchronizeStandardRimeData
                            ? String(localized: "按 RIME 官方规则备份到每台设备的目录")
                            : String(localized: "需要选择 RIME 标准文件夹后才会同步")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
            }

            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "候选学习记录"))
                    Text(
                        model.canSynchronizeStandardRimeData
                            ? String(localized: "通过官方常用词快照合并，不复制运行数据库")
                            : String(localized: "当前不会上传你的输入习惯")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(String(localized: "同步内容"))
        } footer: {
            Text(
                model.canSynchronizeStandardRimeData
                    ? String(localized: "共享文件夹中的资料可被兼容的 RIME 输入法读取。输入洞察、诊断日志、运行数据库和下载资源不会同步。")
                    : String(localized: "私密设置同步不包含用户词典、输入洞察、诊断日志或键盘输入。"))
        }
    }

    private var securitySection: some View {
        Section {
            Label(String(localized: "端到端加密"), systemImage: "lock.shield.fill")
                .foregroundStyle(model.recoveryCode.isEmpty ? .secondary : .primary)

            if !model.recoveryCode.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(String(localized: "恢复码"))
                        .font(.subheadline.weight(.medium))
                    Text(model.recoveryCode)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)

                    AppActionButton(
                        title: String(localized: "保存恢复码"),
                        systemImage: "square.and.arrow.up",
                        prominence: .primary,
                        shareText: model.recoveryCode
                    )

                    AppActionButton(
                        title: String(localized: "使用已有恢复码"),
                        systemImage: "key.fill"
                    ) {
                        showRecoveryCodeImport.toggle()
                    }
                }
                .padding(.vertical, 3)

                if showRecoveryCodeImport {
                    recoveryCodeImportFields
                }
            } else {
                recoveryCodeImportFields
            }
        } header: {
            Text(String(localized: "Universe 私密设置"))
        } footer: {
            Text(String(localized: "恢复码只用于 Universe 加密设置包。它不会加密 RIME 标准同步资料；恢复码丢失后无法读取私密设置包。"))
        }
    }

    private var recoveryCodeImportFields: some View {
        Group {
            SecureField(String(localized: "输入另一台设备的恢复码"), text: $model.recoveryCodeInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(String(localized: "导入恢复码")) {
                Task {
                    await model.importRecoveryCode()
                    if model.recoveryCodeInput.isEmpty {
                        showRecoveryCodeImport = false
                    }
                }
            }
            .disabled(model.recoveryCodeInput.isEmpty)
        }
    }

    private var managementSection: some View {
        Section {
            Button(String(localized: "断开本机同步"), role: .destructive) {
                showDisconnectConfirmation = true
            }
            .disabled(isSynchronizing)
            Button(String(localized: "删除云端数据并断开"), role: .destructive) {
                showRemoteDeletionConfirmation = true
            }
            .disabled(isSynchronizing)
        } header: {
            Text(String(localized: "管理"))
        }
    }

    private var providerBinding: Binding<RimeSyncProvider> {
        Binding {
            model.provider
        } set: { provider in
            model.selectProvider(provider)
            if provider == .localFolder, model.folderName == nil {
                showFolderPicker = true
            }
        }
    }

    private var statusTitle: String {
        switch model.status {
        case .syncing(_): return String(localized: "正在同步")
        case .succeeded(_, _): return String(localized: "同步正常")
        case .failed: return String(localized: "需要处理")
        case .idle, .notConfigured: return model.isConfigured ? String(localized: "同步已配置") : String(localized: "设置云同步")
        }
    }

    private var statusColor: Color {
        switch model.status {
        case .succeeded(_, _): return .green
        case .failed: return .orange
        case .syncing(_), .idle, .notConfigured: return .primary
        }
    }

    private var isSynchronizing: Bool {
        if case .syncing(_) = model.status { return true }
        return false
    }

    private var providerFooter: String {
        switch model.provider {
        case .none:
            return String(localized: "当前没有数据离开设备。")
        case .localFolder:
            if model.folderSelectionNeedsRepair {
                return String(localized: "新选择未生效；同步已暂停，请重新选择一个可写文件夹。")
            }
            return String(localized: "所选文件夹就是 RIME 的共享资料夹。请在其他设备的 RIME 中配置同一路径；里面的标准 RIME 资料不由 Universe 加密。")
        case .webDAV:
            return String(localized: "推荐使用 HTTPS。WebDAV 仅存放加密的 Universe 私密设置，不能直接供其他 RIME 输入法作为 sync_dir 使用。")
        }
    }

    private var localFolderTitle: String {
        guard let folderName = model.folderName else { return String(localized: "尚未选择文件夹") }
        return model.folderSelectionNeedsRepair ? String(localized: "之前的：\(folderName)") : folderName
    }

    private func handleFolderSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            // 必须在 fileImporter 回调结束前获取安全作用域。后续异步 Task 仍持有
            // 此访问，才能稳定地预检 iCloud Drive 或第三方文件提供器目录。
            let didStartAccess = url.startAccessingSecurityScopedResource()
            Task {
                defer {
                    if didStartAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                await model.configureLocalFolder(
                    url,
                    hasActivePickerScope: didStartAccess
                )
            }
        case .failure(let error):
            model.reportLocalFolderPickerFailure(error)
        }
    }
}

@MainActor
private func previewSyncModel(
    provider: RimeSyncProvider = .none,
    status: RimeSyncStatus = .notConfigured
) -> RimeSyncViewModel {
    let defaults = UserDefaults(suiteName: "rime-sync-preview-\(UUID().uuidString)") ?? .standard
    if provider == .localFolder {
        let folderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("RIME Standard Sync Preview", isDirectory: true)
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        if let bookmark = try? folderURL.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            defaults.set(bookmark, forKey: "rime_sync_folder_bookmark")
            defaults.set(folderURL.lastPathComponent, forKey: "rime_sync_folder_name")
        }
    }
    let model = RimeSyncViewModel(rimeStore: RimeSettingsStore(), defaults: defaults)
    model.selectProvider(provider)
    model.status = status
    return model
}

@MainActor
private func previewNotificationSettings() -> AppNotificationSettingsModel {
    AppNotificationSettingsModel(
        defaults: UserDefaults(suiteName: "notification-preview-\(UUID().uuidString)") ?? .standard,
        client: PreviewNotificationClient()
    )
}

@MainActor
private final class PreviewNotificationClient: AppNotificationClient {
    func authorizationStatus() async -> AppNotificationAuthorizationStatus { .authorized }
    func requestAuthorization() async throws -> Bool { true }
    func schedule(_ request: AppLocalNotificationRequest) async throws {}
    func cancelPendingNotification(identifier: String) async {}
}

#Preview(String(localized: "未配置")) {
    NavigationStack {
        RimeSyncSettingsView(
            model: previewSyncModel(),
            notificationSettings: previewNotificationSettings()
        )
    }
}

#Preview(String(localized: "同步失败")) {
    NavigationStack {
        RimeSyncSettingsView(
            model: previewSyncModel(
                provider: .webDAV,
                status: .failed(String(localized: "WebDAV 认证失败，请检查账号和权限。"))
            ),
            notificationSettings: previewNotificationSettings()
        )
    }
}

#Preview(String(localized: "RIME 标准同步")) {
    NavigationStack {
        RimeSyncSettingsView(
            model: previewSyncModel(provider: .localFolder, status: .idle),
            notificationSettings: previewNotificationSettings()
        )
    }
}
