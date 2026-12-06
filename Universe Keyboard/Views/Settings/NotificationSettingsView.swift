import SwiftUI
import UIKit

struct NotificationSettingsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var model: AppNotificationSettingsModel
    /// Matches RIME 云同步 page: notification scopes only apply after a sync method is chosen.
    var isRimeSyncMethodConfigured: Bool = false
    /// Search deep link target (`notify.allow` / `notify.status` / `notify.system`).
    var anchor: String? = nil

    private var rimeSyncNotificationsAvailable: Bool {
        model.notificationsEnabled && isRimeSyncMethodConfigured
    }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                systemNotificationsSection
                operationToastSection
            }
            .navigationTitle(String(localized: "通知与提醒"))
            .navigationBarTitleDisplayMode(.inline)
            .tint(.primary)
            .onAppear {
                if let anchor { proxy.scrollTo(anchor, anchor: .top) }
            }
            .task { await model.refreshAuthorizationStatus() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await model.refreshAuthorizationStatus() }
            }
        }
    }

    private var systemNotificationsSection: some View {
        Section {
            Toggle(
                String(localized: "允许 App 通知"),
                isOn: Binding(
                    get: { model.notificationsEnabled },
                    set: { enabled in
                        Task { await model.setNotificationsEnabled(enabled) }
                    }
                )
            )
            .toggleStyle(.appSwitch)
            .id("notify.allow")

            // Always mounted + disabled when master off or sync method unset (no Form remount).
            RimeSyncNotificationControls(
                model: model,
                title: String(localized: "RIME 云同步"),
                detail: isRimeSyncMethodConfigured
                    ? String(localized: "选择手动或自动同步时需要提醒你的内容。")
                    : String(localized: "请先在「RIME 云同步」中选择同步方式后，再开启此类通知。"),
                isSyncMethodConfigured: isRimeSyncMethodConfigured
            )
            .disabled(!rimeSyncNotificationsAvailable)
            .opacity(rimeSyncNotificationsAvailable ? 1 : 0.48)

            #if DEBUG
                DiagnosticsHighFidelityExpiryNotificationControls(model: model)
                    .disabled(!model.notificationsEnabled)
                    .opacity(model.notificationsEnabled ? 1 : 0.48)
            #endif

            // Notice / system-settings deep link are rare, slow-changing states — safe to
            // mount only when needed (avoids empty Form rows from opacity-0 placeholders).
            if let notice = model.notice, !notice.isEmpty {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            // Only mounted when authorization is denied — the single state in which the
            // deep link is actionable, so `notify.system` resolves exactly when it exists.
            if model.authorizationStatus == .denied {
                Button(String(localized: "前往系统设置"), systemImage: "gearshape") {
                    guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else {
                        return
                    }
                    openURL(url)
                }
                .id("notify.system")
            }
        } header: {
            Text(String(localized: "系统通知"))
        } footer: {
            Text(systemNotificationsFooter)
        }
    }

    private var systemNotificationsFooter: String {
        var parts = [model.permissionSummary]
        parts.append(String(localized: "关闭总开关会暂停所有系统通知，但会保留你选择的通知类别；重新开启后继续使用原来的选择。"))
        if !isRimeSyncMethodConfigured {
            parts.append(String(localized: "RIME 云同步相关通知需先在设置中配置同步方式后才可开启。"))
        }
        return parts.joined(separator: " ")
    }

    private var operationToastSection: some View {
        Section {
            Toggle(
                isOn: Binding(
                    get: { model.operationToastsEnabled },
                    set: { model.setOperationToastsEnabled($0) }
                )
            ) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "操作状态提示"))
                    Text(String(localized: "在 App 底部显示同步、下载、部署和词典操作的进度与结果。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.appSwitch)
            .id("notify.status")
        } header: {
            Text(String(localized: "App 内提示"))
        } footer: {
            Text(String(localized: "此开关不需要系统通知权限。关闭后，当前提示会立即消失，之后也不会弹出新的全局提示；各功能页面仍会显示详细状态和错误。重新开启不会重复显示过去的提示。"))
        }
    }

}

#if DEBUG
    /// Debug 短时采样仍是统一通知类别，而非第二套权限模型；选择与诊断页共用。
    struct DiagnosticsHighFidelityExpiryNotificationControls: View {
        @Bindable var model: AppNotificationSettingsModel

        private var categoryOn: Bool {
            model.isCategoryEnabled(.diagnosticsHighFidelityExpiry)
        }

        var body: some View {
            Toggle(
                isOn: Binding(
                    get: { categoryOn },
                    set: { selected in
                        Task {
                            await model.setCategorySelected(
                                selected,
                                category: .diagnosticsHighFidelityExpiry
                            )
                        }
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "首屏高保真诊断结束"))
                    Text(String(localized: "仅 Debug；30 分钟短时采样结束后提醒你。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.appSwitch)
        }
    }
#endif

/// 两个设置入口复用同一组控件，避免标题、子项和父子开关规则逐渐分叉。
struct RimeSyncNotificationControls: View {
    @Bindable var model: AppNotificationSettingsModel
    let title: String
    let detail: String
    /// When false, category/scopes present as off and cannot be turned on (product gate).
    var isSyncMethodConfigured: Bool = true

    /// Effective on state for UI: requires sync method + category selection + deliverability.
    private var categoryOn: Bool {
        isSyncMethodConfigured && model.isCategoryEnabled(.rimeSync)
    }

    var body: some View {
        Toggle(
            isOn: Binding(
                get: { categoryOn },
                set: { selected in
                    guard isSyncMethodConfigured else { return }
                    Task { await model.setCategorySelected(selected, category: .rimeSync) }
                }
            )
        ) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.appSwitch)

        // Always-mounted scopes; disabled when category off or sync method unset.
        Group {
            ForEach(RimeSyncNotificationScope.allCases, id: \.self) { scope in
                let scopeOn =
                    isSyncMethodConfigured
                    && model.isCategoryEnabled(.rimeSync)
                    && model.isRimeSyncScopeSelected(scope)
                Toggle(
                    isOn: Binding(
                        get: { scopeOn },
                        set: { selected in
                            guard isSyncMethodConfigured else { return }
                            Task {
                                await model.setRimeSyncScopeSelected(selected, scope: scope)
                            }
                        }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(scope.title)
                        Text(scope.notificationDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 16)
                }
                .toggleStyle(.appSwitch)
            }
        }
        .disabled(!categoryOn)
        .opacity(categoryOn ? 1 : 0.48)
    }
}
