import Foundation
import KeyboardCore
import Observation
import RimeBridge
import SwiftUI

@MainActor
protocol RimeSettingsPersisting {
    func string(forKey key: String) -> String?
    func integer(forKey key: String) -> Int
    func bool(forKey key: String) -> Bool
    func hasValue(forKey key: String) -> Bool
    func set(_ value: Any?, forKey key: String)
    func synchronize()
}

@MainActor
struct SharedDefaultsRimeSettingsPersistence: RimeSettingsPersisting {
    private let defaults =
        UserDefaults(suiteName: "group.com.DoubleShy0N.Universe-Keyboard") ?? .standard

    func string(forKey key: String) -> String? { defaults.string(forKey: key) }
    func integer(forKey key: String) -> Int { defaults.integer(forKey: key) }
    func bool(forKey key: String) -> Bool { defaults.bool(forKey: key) }
    func hasValue(forKey key: String) -> Bool { defaults.object(forKey: key) != nil }
    func set(_ value: Any?, forKey key: String) { defaults.set(value, forKey: key) }
    func synchronize() { defaults.synchronize() }
}

enum RimeDeploymentState {
    case idle, needsDeploy, triggered, deploying, deployed, failed

    var allowsCancel: Bool {
        switch self {
        case .triggered, .deploying, .failed: return true
        case .idle, .needsDeploy, .deployed: return false
        }
    }

    var icon: String {
        switch self {
        case .idle: return "circle"
        case .needsDeploy: return "exclamationmark.circle.fill"
        case .triggered: return "hourglass"
        case .deploying: return "arrow.triangle.2.circlepath"
        case .deployed: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .idle, .needsDeploy, .triggered: return .orange
        case .deploying: return .primary
        case .deployed: return .green
        case .failed: return .red
        }
    }

    var label: String {
        switch self {
        case .idle: return String(localized: "未部署")
        case .needsDeploy: return String(localized: "需重新部署")
        case .triggered: return String(localized: "准备部署…")
        case .deploying: return String(localized: "正在部署…")
        case .deployed: return String(localized: "已部署")
        case .failed: return String(localized: "部署失败")
        }
    }
}

enum RimeUserDictionaryStatusSymbol: Equatable {
    case unavailable
    case off
    case empty
    case ready
    case upToDate
    case changed
    case warning
}

enum RimeAdvancedInputRecoveryAction: Equatable {
    case setCurrentSchema
    case applySettings
    case redownloadSchema

    var title: String {
        switch self {
        case .setCurrentSchema: return String(localized: "设为当前方案")
        case .applySettings: return String(localized: "重新部署")
        case .redownloadSchema: return String(localized: "重新下载雾凇拼音")
        }
    }

    var systemImage: String {
        switch self {
        case .setCurrentSchema: return "keyboard"
        case .applySettings: return "arrow.triangle.2.circlepath"
        case .redownloadSchema: return "arrow.down.circle"
        }
    }
}

@MainActor
@Observable
final class RimeSettingsStore {
    private enum DeploymentRetry {
        /// Prevents the same failed deployment intent from being retried on
        /// every page or scene lifecycle transition.
        static let automaticRetrySuppressedKey = "rime_deploy_auto_retry_suppressed"
    }

    private enum UserDictionaryAutoBackup {
        static let enabledKey = "rime_user_dict_auto_backup_enabled"
        static let throttleInterval: TimeInterval = 12 * 60 * 60

        static func lastRunKey(for schemaID: String) -> String {
            "rime_user_dict_auto_backup_last_run_\(schemaID)"
        }
    }

    private let schemaManager: SchemaManager
    private let persistence: any RimeSettingsPersisting
    /// Per installed build budget of automatic deployment attempts. Written before any
    /// deployment work starts, so a killed launch can only consume attempts.
    private let attemptLedger: RimeDeploymentAttemptLedger
    /// Invalidates an in-flight `triggerDeployment()` so a cancelled attempt
    /// cannot overwrite a later retry or an interrupted-failure UI state.
    private var deploymentUIGeneration = UUID()
    private let userDictionaryBackupService: any RimeUserDictionaryBackingUp
    var pageSize: Double = 9
    var simplified = true
    var fuzzyEnabled = false
    var fuzzyZhZEnabled = true
    var fuzzyChCEnabled = true
    var fuzzyShSEnabled = true
    var fuzzyNLEnabled = true
    var advancedInputMasterEnabled = true
    var advancedInputFeatureEnabled: [RimeAdvancedInputFeature: Bool] = Dictionary(
        uniqueKeysWithValues: RimeAdvancedInputFeature.allCases.map { ($0, true) }
    )
    var lunaPinyinUserDictionaryEnabled = true
    var rimeIceUserDictionaryEnabled = true
    var userDictionaryAutoBackupEnabled = false
    var deploymentState: RimeDeploymentState = .idle
    var deploymentLog: [String] = []
    var updateStatusMessage: String?
    var userDictionaryMessage: String?
    var userDictionaryMessageSucceeded = true
    var userDictionaryMessageVersion = 0
    /// One-shot layout chooser feedback for the global bottom toast (ContentView).
    var layoutToastMessage: String?
    var layoutToastSucceeded = true
    var layoutToastVersion = 0

    init(
        schemaManager: SchemaManager = SchemaManager(),
        persistence: any RimeSettingsPersisting = SharedDefaultsRimeSettingsPersistence(),
        userDictionaryBackupService: any RimeUserDictionaryBackingUp = AppGroupRimeUserDictionaryBackupService(),
        buildIdentifier: String = RimeDeploymentAttemptLedger.currentBuildIdentifier()
    ) {
        self.schemaManager = schemaManager
        self.persistence = persistence
        self.userDictionaryBackupService = userDictionaryBackupService
        self.attemptLedger = RimeDeploymentAttemptLedger(
            persistence: persistence,
            buildIdentifier: buildIdentifier
        )
        // REL-105-D3A (G-A1): install the App-side schema-switch anchor sink so
        // RimeBridge anchors land on the main-App v1 journal instead of being
        // silently dropped. Idempotent across store instances.
        SchemaSwitchDiagnostics.installSharedSink()
    }

    /// See `AppGroupSharedSettingsStore`: XCTest host teardown must not hop
    /// this MainActor class through the isolated-deinit task-local path.
    nonisolated deinit {}

    var schemas: [SchemaMetadata] { schemaManager.schemas }
    var activeSchemaID: String { schemaManager.activeSchemaID }
    var downloadState: DownloadState { schemaManager.downloadState }
    /// Observation token: license acceptance lives on SchemaManager / defaults, so
    /// bump this whenever accept/reject changes so SwiftUI re-reads `licenseAccepted`.
    var licenseAcceptanceEpoch: Int = 0

    var licenseAccepted: Bool {
        _ = licenseAcceptanceEpoch
        return schemaManager.rimeIceLicenseAccepted
    }
    var rimeIceVersion: String? { schemaManager.rimeIceVersion }
    func sourceVariant(for schemaID: String) -> RimeSchemeSourceVariant? {
        schemaManager.sourceVariant(for: schemaID)
    }
    func manifestVersion(for schemaID: String) -> String? {
        schemaManager.manifestVersion(for: schemaID)
    }
    func hasVerifiedReceipt(for schemaID: String) -> Bool {
        schemaManager.hasVerifiedReceipt(for: schemaID)
    }
    var isRimeIceInstalled: Bool {
        schemas.contains { $0.schemaID == "rime_ice" && $0.installed }
    }

    var deploymentStatusHint: String {
        switch deploymentState {
        case .idle: return String(localized: "修改设置后需重新部署方可生效")
        case .needsDeploy: return String(localized: "设置已修改，请点击「应用并重新部署」")
        case .triggered: return String(localized: "主 App 正在准备配置文件…")
        case .deploying: return String(localized: "主 App 正在编译配置和词库…")
        case .deployed: return String(localized: "配置已生效 ✓")
        case .failed: return String(localized: "部署失败，请留在主 App 中重试")
        }
    }

    func licenseAccepted(for schemaID: String) -> Bool {
        _ = licenseAcceptanceEpoch
        return schemaManager.licenseAccepted(for: schemaID)
    }

    func load() {
        let savedPageSize = persistence.integer(forKey: "rime_page_size")
        pageSize = Double(savedPageSize > 0 ? savedPageSize : 9)
        simplified =
            persistence.hasValue(forKey: "rime_simplification")
            ? persistence.bool(forKey: "rime_simplification") : true
        fuzzyEnabled = boolPreference(forKey: RimeFuzzyPinyinSettings.enabledKey, defaultValue: false)
        fuzzyZhZEnabled = boolPreference(forKey: RimeFuzzyPinyinSettings.zhZKey, defaultValue: true)
        fuzzyChCEnabled = boolPreference(forKey: RimeFuzzyPinyinSettings.chCKey, defaultValue: true)
        fuzzyShSEnabled = boolPreference(forKey: RimeFuzzyPinyinSettings.shSKey, defaultValue: true)
        fuzzyNLEnabled = boolPreference(forKey: RimeFuzzyPinyinSettings.nLKey, defaultValue: true)
        advancedInputMasterEnabled = boolPreference(
            forKey: RimeAdvancedInputSettings.masterEnabledKey,
            defaultValue: true
        )
        advancedInputFeatureEnabled = Dictionary(
            uniqueKeysWithValues: RimeAdvancedInputFeature.allCases.map { feature in
                (
                    feature,
                    boolPreference(
                        forKey: RimeAdvancedInputSettings.enabledKey(for: feature),
                        defaultValue: true
                    )
                )
            }
        )
        lunaPinyinUserDictionaryEnabled = boolPreference(
            forKey: RimeUserDictionarySettings.lunaPinyinEnabledKey,
            defaultValue: true
        )
        rimeIceUserDictionaryEnabled = boolPreference(
            forKey: RimeUserDictionarySettings.rimeIceEnabledKey,
            defaultValue: true
        )
        userDictionaryAutoBackupEnabled = boolPreference(
            forKey: UserDictionaryAutoBackup.enabledKey,
            defaultValue: false
        )
        seedFirstLaunchBuiltinDeploymentIntentIfNeeded()
        refreshDeploymentState()
    }

    func stop() {}

    func savePreferences() {
        persistence.set(Int(pageSize), forKey: "rime_page_size")
        persistence.set(simplified, forKey: "rime_simplification")
        persistence.synchronize()
    }

    func saveFuzzyPinyinSettings() {
        // TD-010: never schedule deploy from an unsupported scheme's settings UI.
        // Preferences may still be written only when capability allows (callers gate toggles).
        guard supportsManagedFuzzyPinyin else { return }
        persistence.set(fuzzyEnabled, forKey: RimeFuzzyPinyinSettings.enabledKey)
        persistence.set(fuzzyZhZEnabled, forKey: RimeFuzzyPinyinSettings.zhZKey)
        persistence.set(fuzzyChCEnabled, forKey: RimeFuzzyPinyinSettings.chCKey)
        persistence.set(fuzzyShSEnabled, forKey: RimeFuzzyPinyinSettings.shSKey)
        persistence.set(fuzzyNLEnabled, forKey: RimeFuzzyPinyinSettings.nLKey)
        updateFuzzyDeploymentIntent()
    }

    func saveAdvancedInputSettings() {
        guard supportsProductAdvancedInput else { return }
        persistence.set(advancedInputMasterEnabled, forKey: RimeAdvancedInputSettings.masterEnabledKey)
        for feature in RimeAdvancedInputFeature.allCases {
            persistence.set(
                isAdvancedInputFeatureEnabled(feature),
                forKey: RimeAdvancedInputSettings.enabledKey(for: feature)
            )
        }
        updateAdvancedInputDeploymentIntent()
    }

    func saveUserDictionarySettings() {
        persistence.set(
            lunaPinyinUserDictionaryEnabled,
            forKey: RimeUserDictionarySettings.lunaPinyinEnabledKey
        )
        persistence.set(
            rimeIceUserDictionaryEnabled,
            forKey: RimeUserDictionarySettings.rimeIceEnabledKey
        )
        updateUserDictionaryDeploymentIntent()
    }

    func saveUserDictionaryAutoBackupSetting() {
        persistence.set(userDictionaryAutoBackupEnabled, forKey: UserDictionaryAutoBackup.enabledKey)
        persistence.synchronize()
    }

    func userDictionaryLearningStatusText(for schemaID: String) -> String {
        if schemaID == "rime_ice" && !isRimeIceInstalled {
            return String(localized: "安装雾凇拼音后可用。")
        }
        if !isUserDictionaryEnabled(for: schemaID) {
            return String(localized: "已关闭：键盘不会调整这个方案的候选顺序。")
        }
        switch deploymentState {
        case .needsDeploy:
            return String(localized: "等待应用：设置会自动生效。")
        case .triggered, .deploying:
            return String(localized: "正在应用：完成后键盘会按你的选择学习。")
        case .failed:
            return String(localized: "应用失败：请回到主 App 后重试。")
        case .idle, .deployed:
            return String(localized: "已开启：键盘会记住你常选的词。")
        }
    }

    func userDictionaryBackupStatusText(for schemaID: String) -> String {
        if schemaID == "rime_ice" && !isRimeIceInstalled {
            return String(localized: "安装雾凇拼音后可用。")
        }
        let status = userDictionaryBackupService.status(for: schemaID)
        switch status.readiness {
        case .noLearningData:
            return String(localized: "暂无学习记录，暂时不用备份。")
        case .needsInitialBackup:
            return String(localized: "已有学习记录，可以先备份一份。")
        case .upToDate:
            return String(localized: "已备份，暂无新的学习记录。")
        case .hasNewLearningData:
            return String(localized: "有新的学习记录，可以更新备份。")
        case .unknown:
            if let date = status.latestBackupDate {
                return String(localized: "无法确认是否有新变化，可以重新备份。最近备份：\(Self.backupDateFormatter.string(from: date))")
            }
            return String(localized: "无法确认是否有新变化，可以重新备份。")
        }
    }

    func userDictionaryListStatusText(for schemaID: String) -> String {
        if schemaID == "rime_ice" && !isRimeIceInstalled {
            return String(localized: "安装后可用")
        }
        guard isUserDictionaryEnabled(for: schemaID) else {
            return String(localized: "已关闭")
        }

        switch userDictionaryBackupService.status(for: schemaID).readiness {
        case .noLearningData:
            return String(localized: "已开启 · 暂无学习记录")
        case .needsInitialBackup:
            return String(localized: "已开启 · 可以备份")
        case .upToDate:
            return String(localized: "已开启 · 已备份")
        case .hasNewLearningData:
            return String(localized: "已开启 · 有新的学习记录")
        case .unknown:
            return String(localized: "已开启 · 可重新备份")
        }
    }

    func userDictionaryStatusSymbol(for schemaID: String) -> RimeUserDictionaryStatusSymbol {
        if schemaID == "rime_ice" && !isRimeIceInstalled {
            return .unavailable
        }
        guard isUserDictionaryEnabled(for: schemaID) else {
            return .off
        }

        switch userDictionaryBackupService.status(for: schemaID).readiness {
        case .noLearningData:
            return .empty
        case .needsInitialBackup:
            return .ready
        case .upToDate:
            return .upToDate
        case .hasNewLearningData:
            return .changed
        case .unknown:
            return .warning
        }
    }

    func rimeIceAdvancedInputDiagnostic(logResult: Bool = false) -> RimeLuaCapabilityDiagnostic {
        schemaManager.rimeIceLuaCapabilityDiagnostic(logResult: logResult)
    }

    func isAdvancedInputFeatureEnabled(_ feature: RimeAdvancedInputFeature) -> Bool {
        advancedInputFeatureEnabled[feature] ?? true
    }

    func setAdvancedInputFeature(_ feature: RimeAdvancedInputFeature, enabled: Bool) {
        guard supportsProductAdvancedInput else { return }
        advancedInputFeatureEnabled[feature] = enabled
        saveAdvancedInputSettings()
    }

    /// Layout-bound scheme id used to gate settings honesty (TD-010).
    var settingsCapabilitySchemaID: String {
        RimeSchemeCapabilityMatrix.settingsCapabilitySchemaID(
            layoutStyle: layoutStyle,
            schemeBinding26: schemeBinding26,
            schemeBinding9: schemeBinding9,
            activeSchemaID: activeSchemaID
        )
    }

    var settingsCapabilityProfile: RimeSchemeCapabilityProfile {
        RimeSchemeCapabilityMatrix.profile(for: settingsCapabilitySchemaID)
    }

    var supportsManagedFuzzyPinyin: Bool {
        settingsCapabilityProfile.supportsManagedFuzzyPinyin
    }

    var supportsProductAdvancedInput: Bool {
        settingsCapabilityProfile.supportsProductAdvancedInput
    }

    /// Display name for the scheme that currently gates fuzzy / advanced-input UI.
    var settingsCapabilitySchemeDisplayName: String {
        displayName(forSchemaID: settingsCapabilitySchemaID)
    }

    var fuzzyPinyinCapabilityStatusText: String {
        let schemaName = settingsCapabilitySchemeDisplayName
        guard supportsManagedFuzzyPinyin else {
            return String(localized: "当前方案（\(schemaName)）暂不支持该功能。你的选择会保留，切换到支持的方案（如雾凇拼音）后可再开启。")
        }
        return String(localized: "修改模糊音设置会触发 RIME 重新部署。部署完成后设置才会在键盘中生效。")
    }

    func supportedAdvancedInputFeatures(for schemaID: String) -> Set<RimeAdvancedInputFeature> {
        let profile = RimeSchemeCapabilityMatrix.profile(for: schemaID)
        return profile.supportsProductAdvancedInput ? Set(RimeAdvancedInputFeature.allCases) : []
    }

    func advancedInputFeatureIsSupported(_ feature: RimeAdvancedInputFeature) -> Bool {
        supportedAdvancedInputFeatures(for: settingsCapabilitySchemaID).contains(feature)
    }

    var activeSchemaSupportsAdvancedInput: Bool {
        supportsProductAdvancedInput
    }

    var activeSchemaAdvancedInputStatusText: String {
        let schemaName = settingsCapabilitySchemeDisplayName
        let schemaID = settingsCapabilitySchemaID
        guard supportsProductAdvancedInput else {
            if let nativeNote = RimeSchemeNativeUsageGuide.advancedInputStatusNote(for: schemaID) {
                return nativeNote + String(localized: " 雾凇产品化开关的选择会保留，切回支持的方案后仍可用。")
            }
            return String(localized: "当前方案（\(schemaName)）暂不支持该功能。你的选择会保留，切换到支持的方案后可用。")
        }

        if !advancedInputMasterEnabled {
            return String(localized: "高级输入功能已关闭。基础拼音输入不受影响。")
        }

        switch deploymentState {
        case .needsDeploy:
            return String(localized: "设置已修改，重新部署后在键盘中生效。")
        case .triggered, .deploying:
            return String(localized: "正在应用设置，完成后回到键盘即可使用。")
        case .failed:
            return String(localized: "设置应用失败，请重新部署后再试。")
        case .idle, .deployed:
            return String(localized: "\(schemaName) 支持这些高级输入功能（触发以本页「怎么使用」为准）。")
        }
    }

    func advancedInputStatusText(for diagnostic: RimeLuaCapabilityDiagnostic) -> String {
        if diagnostic.status == .available, !advancedInputMasterEnabled {
            return String(localized: "未开启")
        }

        switch diagnostic.status {
        case .available:
            return String(localized: "基础检查通过")
        case .notInstalled:
            return String(localized: "安装后可用")
        case .inactiveSchema:
            return String(localized: "未使用")
        case .needsDeploy:
            return String(localized: "需要重新部署")
        case .engineUnavailable, .runtimeModuleMissing, .schemaMissing, .schemaStripped, .luaFilesMissing:
            return String(localized: "暂不可用")
        }
    }

    func advancedInputStatusDetail(for diagnostic: RimeLuaCapabilityDiagnostic) -> String {
        if diagnostic.status == .available, !advancedInputMasterEnabled {
            return String(localized: "高级输入功能已关闭。基础拼音输入可以继续使用。")
        }

        switch diagnostic.status {
        case .available:
            return String(localized: "文件、部署和基础动态候选检查正常；日期、时间等高级输入可以使用。")
        case .notInstalled:
            return String(localized: "安装雾凇拼音后，可以检查日期、时间、计算器等高级输入功能。")
        case .inactiveSchema:
            return String(localized: "当前键盘没有使用雾凇拼音。设为当前方案并应用后，再检查高级输入功能。")
        case .needsDeploy:
            return String(localized: "雾凇拼音文件已准备好，但最新设置还没有应用到 RIME。")
        case .engineUnavailable:
            return String(localized: "当前键盘引擎未启用高级输入能力，基础输入仍可继续使用。")
        case .runtimeModuleMissing:
            return String(localized: "当前键盘没有加载高级输入能力，日期、时间等动态候选不会出现。请重新部署后检查诊断日志。")
        case .schemaMissing:
            return String(localized: "没有找到雾凇拼音配置文件，基础输入可能会回退到其他方案。")
        case .schemaStripped:
            return String(localized: "当前安装缺少高级输入配置，需要重新下载完整的雾凇拼音文件。")
        case .luaFilesMissing:
            return String(localized: "当前安装缺少高级输入脚本，需要重新下载完整的雾凇拼音文件。")
        }
    }

    func advancedInputRecoveryAction(for diagnostic: RimeLuaCapabilityDiagnostic) -> RimeAdvancedInputRecoveryAction? {
        switch diagnostic.status {
        case .inactiveSchema:
            return .setCurrentSchema
        case .needsDeploy:
            return .applySettings
        case .schemaMissing, .schemaStripped, .luaFilesMissing:
            return .redownloadSchema
        case .available, .notInstalled, .engineUnavailable, .runtimeModuleMissing:
            return nil
        }
    }

    func userDictionaryHasBackup(for schemaID: String) -> Bool {
        userDictionaryBackupService.status(for: schemaID).latestBackupDate != nil
    }

    func userDictionaryCanBackup(for schemaID: String) -> Bool {
        userDictionaryBackupService.status(for: schemaID).canBackup
    }

    func backupUserDictionary(for schemaID: String) {
        let name = displayName(forSchemaID: schemaID)
        let result = userDictionaryBackupService.backup(schemaID: schemaID, displayName: name)
        presentUserDictionaryMessage(result.message, succeeded: result.succeeded)
    }

    func runAutomaticUserDictionaryBackupIfNeeded() {
        guard userDictionaryAutoBackupEnabled else { return }
        let backedUpNames = ["luna_pinyin", "rime_ice"].compactMap { schemaID -> String? in
            guard schemaID != "rime_ice" || isRimeIceInstalled else { return nil }
            guard shouldRunAutomaticBackup(for: schemaID) else { return nil }
            let status = userDictionaryBackupService.status(for: schemaID)
            guard status.canBackup else { return nil }

            let name = displayName(forSchemaID: schemaID)
            let result = userDictionaryBackupService.backup(schemaID: schemaID, displayName: name)
            guard result.succeeded else { return nil }
            persistence.set(
                Int(Date().timeIntervalSince1970), forKey: UserDictionaryAutoBackup.lastRunKey(for: schemaID))
            return name
        }

        guard !backedUpNames.isEmpty else { return }
        persistence.synchronize()
        presentUserDictionaryMessage(
            String(localized: "已自动备份 \(backedUpNames.joined(separator: "、")) 的学习记录。"),
            succeeded: true
        )
    }

    func restoreLatestUserDictionaryBackup(for schemaID: String) {
        let name = displayName(forSchemaID: schemaID)
        let result = userDictionaryBackupService.restoreLatest(schemaID: schemaID, displayName: name)
        presentUserDictionaryMessage(result.message, succeeded: result.succeeded)
        guard result.succeeded else { return }
        persistence.set(true, forKey: RimeUserDictionarySettings.pendingDeployKey)
        markDeploymentNeeded(reason: String(localized: "\(name) 的学习记录已恢复"))
    }

    func switchToSchema(_ schemaID: String) async {
        // #623 P-A：签名快路径已就地完成切换时不要再强制全量部署，
        // 否则每次切方案都会白跑一遍 ~11 秒的部署（RIME-PERF-107-SWITCH-SKIP-001）。
        guard schemaManager.switchToSchema(schemaID) else { return }
        await triggerDeployment()
    }
    func acceptLicense() { acceptLicense(for: "rime_ice") }
    func acceptLicense(for schemaID: String) {
        schemaManager.acceptLicense(for: schemaID)
        licenseAcceptanceEpoch += 1
    }
    func startDownload() { startDownload(schemaID: "rime_ice") }
    func startDownload(schemaID: String) { schemaManager.startDownload(schemaID: schemaID) }
    func cancelDownload() { schemaManager.cancelDownload() }
    func forceRedownload() { forceRedownload(schemaID: "rime_ice") }
    func forceRedownload(schemaID: String) {
        updateStatusMessage = nil
        schemaManager.forceRedownload(schemaID: schemaID)
    }
    func uninstallRimeIce() { uninstallSchema("rime_ice") }
    func uninstallSchema(_ schemaID: String) { schemaManager.uninstallSchema(schemaID) }

    // MARK: - Keyboard layout / T9

    var layoutStyle: KeyboardLayoutStyle { schemaManager.currentLayoutStyle() }
    var t9ReadinessMatched: Bool { schemaManager.currentT9ReadinessMatched() }
    var rimeIceInstalledFilesExist: Bool { schemaManager.rimeIceFilesExist() }
    var schemeBinding26: String { schemaManager.schemeBinding26() }
    var schemeBinding9: String? { schemaManager.schemeBinding9() }

    /// Installed schemes usable for the 26-key slot (ADR 0026).
    ///
    /// PB-017 PR-3：内置双拼变体（免下载、词库复用宿主）作为 26 键槽位可选项
    /// 追加在后；它们不在 `RimeSchemeCatalog` 下载目录里，切换时由
    /// `setSchemeBinding26` 物化模板到共享 Rime 目录后走既有部署链。
    var twentySixKeySchemeChoices: [SchemaMetadata] {
        let installedChoices = schemas.filter {
            $0.installed && RimeRuntimeSelection.isTwentySixKeyCapable($0.schemaID)
        }
        return installedChoices + Self.shuangpinTwentySixKeyChoices
    }

    /// PB-017 PR-3：内置双拼 26 键槽位选项（小鹤 / 自然码，builtin 免下载语义）。
    static var shuangpinTwentySixKeyChoices: [SchemaMetadata] {
        RimeShuangpinVariant.allCases.map { variant in
            SchemaMetadata(
                schemaID: variant.schemaID,
                name: variant.displayName,
                description: String(localized: "内置双拼方案，键位映射跟随 \(variant.displayName)官方规则，词库复用当前宿主全拼方案。"),
                source: .builtin,
                version: "1.0",
                installed: true,
                requiresLua: false,
                downloadSize: String(localized: "内置"),
                installedSize: nil,
                licenseName: nil,
                licenseDescriptor: nil,
                supportsUserDictionary: false,
                isDownloadable: false
            )
        }
    }

    /// Nine-key rows from the registry plus whether that family is installed.
    var nineKeySchemeChoices: [(id: String, name: String)] {
        NineKeySchemeRegistry.entries.compactMap { scheme in
            let installed: Bool
            switch scheme.familyID {
            case "rime_ice":
                installed = rimeIceInstalledFilesExist
            case "wanxiang":
                installed = schemaManager.wanxiangFamilyInstalled()
            case "luna_pinyin":
                installed = schemaManager.lunaPinyinFamilyInstalled()
            default:
                installed = false
            }
            guard installed else { return nil }
            return (scheme.schemaID, Self.nineKeySchemeTitle(scheme))
        }
    }

    static func nineKeySchemeTitle(_ scheme: NineKeyScheme) -> String {
        switch scheme.familyID {
        case "rime_ice":
            return String(localized: "雾凇九键")
        case "wanxiang":
            return String(localized: "万象九键")
        case "luna_pinyin":
            return String(localized: "朙月九键")
        default:
            return scheme.schemaID
        }
    }

    func selectTwentySixKeyLayout() {
        schemaManager.selectTwentySixKeyLayout()
    }

    func enableNineKeyLayout() async -> String? {
        await schemaManager.enableNineKeyLayout()
    }

    func persistNineKeyLayoutWhenReady() {
        T9DeploymentSupport.persistLayout(.nineKey, settings: schemaManager.settings)
        schemaManager.settings.set("t9", forKey: KeyboardLayoutSettingsKey.schemeBinding9)
    }

    func setSchemeBinding26(_ schemaID: String) async {
        guard RimeRuntimeSelection.isTwentySixKeyCapable(schemaID) else { return }
        guard let variant = RimeShuangpinVariant.allCases.first(where: { $0.schemaID == schemaID })
        else {
            schemaManager.setSchemeBinding26(schemaID)
            await triggerDeployment()
            return
        }

        let priorBinding = schemaManager.settings.string(forKey: KeyboardLayoutSettingsKey.schemeBinding26)
        let priorActiveSchema = schemaManager.settings.string(forKey: "rime_active_schema")
        let provenanceKey = RimeShuangpinHostProvenance.key(for: variant)

        guard let host = shuangpinHost(for: variant),
            let sharedDataURL = schemaManager.archiveInstaller.sharedDataDirectoryURL()
        else {
            schemaManager.settings.removeObject(forKey: provenanceKey)
            schemaManager.settings.synchronize()
            appendDeploymentLog(String(localized: "⚠️ 双拼方案写入失败：共享目录或宿主资源不可用。"))
            return
        }

        do {
            _ = try RimeConfigTemplates.materializeShuangpinSchema(
                variant: variant,
                baseSchemaID: host.rawValue,
                into: sharedDataURL
            )
            schemaManager.settings.set(host.rawValue, forKey: provenanceKey)
            schemaManager.settings.set(schemaID, forKey: KeyboardLayoutSettingsKey.schemeBinding26)
            schemaManager.settings.set(schemaID, forKey: "rime_active_schema")
            schemaManager.settings.synchronize()
            // S1-3 (PB-LOG-D3-BLINDSPOT-IMPL-001): materialization success line,
            // emitted after the provenance/binding writes + synchronize().
            Logger.shared.info(
                "SCHEMA materialize id=\(schemaID) hostBase=\(host.rawValue) result=ok",
                category: .config
            )
            // REL-105-D3A (G-A1/G-A2): the same result on the v1 journal pipe,
            // plus the persisted deployment intent. If triggerDeployment is
            // skipped below (deployment already in flight) the intent survives
            // and the next triggerPendingDeploymentIfNeeded pass self-heals.
            RimeSchemaSwitchAnchorSink.shared.emit(
                .anchor(
                    .init(
                        operationID: UUID(),
                        stage: .materialize,
                        outcome: .succeeded,
                        requestedSchema: DiagnosticEvent.SchemaSwitchSchema(schemaID: schemaID),
                        hostSchema: DiagnosticEvent.SchemaSwitchSchema(schemaID: host.rawValue)
                    )
                ),
                level: .info
            )
            persistSwitchDeploymentIntent()
        } catch {
            // Preferences have no transaction. Restore any partial prefix, keep
            // the prior route active, and never deploy an unusable template.
            Logger.shared.warning(
                "SCHEMA materialize id=\(schemaID) hostBase=\(host.rawValue) "
                    + "result=fail reason=\(error.localizedDescription)",
                category: .config
            )
            RimeSchemaSwitchAnchorSink.shared.emit(
                .anchor(
                    .init(
                        operationID: UUID(),
                        stage: .materialize,
                        outcome: .failed,
                        requestedSchema: DiagnosticEvent.SchemaSwitchSchema(schemaID: schemaID),
                        hostSchema: DiagnosticEvent.SchemaSwitchSchema(schemaID: host.rawValue),
                        failure: .materializeWriteFailed
                    )
                ),
                level: .warning
            )
            schemaManager.settings.set(priorBinding, forKey: KeyboardLayoutSettingsKey.schemeBinding26)
            schemaManager.settings.set(priorActiveSchema, forKey: "rime_active_schema")
            schemaManager.settings.removeObject(forKey: provenanceKey)
            schemaManager.settings.synchronize()
            appendDeploymentLog(String(localized: "⚠️ 双拼方案模板写入失败：\(error.localizedDescription)"))
            return
        }

        await triggerDeployment()
    }

    /// PB-017 PR-3：切换到内置双拼时，把对应 schema 模板物化到共享 Rime 目录。
    ///
    /// 宿主词库跟随当前激活宿主（`luna_pinyin` / `rime_ice`），其它激活态兜底
    /// `luna_pinyin`（预研拍板 4）。物化失败不阻断绑定切换：扩展部署时既有管线
    /// 会给出可观察的失败路径（ADR 0001，扩展侧不部署）。
    /// 拍板 4：激活宿主 ∈ {`luna_pinyin`, `rime_ice`} 时跟随，否则兜底 `luna_pinyin`。
    static func shuangpinHostBaseSchemaID(forActiveSchemaID activeSchemaID: String?) -> String {
        let normalized = RimeSchemeCapabilityMatrix.normalizeSchemaID(activeSchemaID ?? "")
        switch normalized {
        case "luna_pinyin", "rime_ice":
            return normalized
        default:
            return "luna_pinyin"
        }
    }

    private func shuangpinHost(for variant: RimeShuangpinVariant) -> RimeShuangpinHostProvenance? {
        switch activeSchemaID {
        case "luna_pinyin":
            return .lunaPinyin
        case "rime_ice" where schemaManager.archiveInstaller.rimeIceShuangpinInventoryIsComplete():
            return .rimeIce
        case "rime_ice":
            appendDeploymentLog(String(localized: "⚠️ 雾凇辅助资源不完整，双拼模板回退朙月。"))
            return .lunaPinyin
        default:
            return .lunaPinyin
        }
    }

    func setSchemeBinding9(_ schemaID: String) async -> String? {
        await schemaManager.setSchemeBinding9(schemaID)
    }

    /// Switches the nine-key binding. Ready targets only write the binding;
    /// other targets go through the existing enable path.
    func selectNineKeyScheme(_ schemaID: String) async -> String? {
        await setSchemeBinding9(schemaID)
    }

    func enableNineKeyLayout(schemeID: String) async -> String? {
        await schemaManager.enableNineKeyLayout(schemeID: schemeID)
    }

    /// Persists nine-key layout without rewriting `schemeBinding9`.
    func persistNineKeyLayoutKeepingBinding() {
        T9DeploymentSupport.persistLayout(.nineKey, settings: schemaManager.settings)
    }

    /// Blank and missing bindings display as fog `t9`.
    var displayedNineKeySchemeID: String {
        Self.normalizedNineKeySchemaID(schemeBinding9) ?? "t9"
    }

    /// Same trimming rule as `RimeRuntimeSelection.normalizedSchemaID`.
    /// Implemented here so the app does not call that private function.
    static func normalizedNineKeySchemaID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Where “九宫格拼音” should go for the current binding.
    func nineKeyLayoutEntry() -> NineKeyLayoutEntry {
        let target = Self.normalizedNineKeySchemaID(schemeBinding9) ?? "t9"
        guard target != "t9", let scheme = NineKeySchemeRegistry.scheme(target) else {
            return .existingFogFlow
        }
        let installed: Bool
        switch scheme.familyID {
        case "rime_ice":
            installed = rimeIceInstalledFilesExist
        case "wanxiang":
            installed = schemaManager.wanxiangFamilyInstalled()
        case "luna_pinyin":
            installed = schemaManager.lunaPinyinFamilyInstalled()
        default:
            installed = false
        }
        guard installed else { return .existingFogFlow }
        if schemaManager.nineKeySchemeIsReady(target) {
            return .persistLayoutKeepingBinding
        }
        return .enableInstalledScheme(target)
    }

    func ensureLayoutSchemeBindingsMigrated() {
        schemaManager.ensureLayoutSchemeBindingsMigrated()
    }

    func checkForUpdateAndDownload() async {
        await checkForUpdateAndDownload(schemaID: "rime_ice")
    }

    func checkForUpdateAndDownload(schemaID: String) async {
        updateStatusMessage = nil
        guard await schemaManager.checkForUpdate(schemaID: schemaID) else {
            updateStatusMessage = String(localized: "已是最新版本")
            return
        }
        schemaManager.startDownload(schemaID: schemaID)
    }

    func handleDownloadStateChange() {
        switch downloadState {
        case .deploying:
            guard deploymentState != .deploying else { return }
            deploymentState = .deploying
            deploymentLog = [String(localized: "→ 正在部署下载后的 RIME 方案")]
        case .completed:
            deploymentState = .deployed
            deploymentLog = [String(localized: "✓ RIME 方案已下载并部署")]
        case .failed where deploymentState == .deploying:
            deploymentState = .failed
            deploymentLog = [String(localized: "✗ RIME 方案部署失败")]
        case .failed:
            refreshDeploymentState()
        case .idle, .fetchingReleaseInfo, .downloading, .extracting, .postProcessing:
            refreshDeploymentState()
        }
    }

    /// Manual "apply and redeploy" from keyboard settings.
    ///
    /// A human decision always wins over the automatic budget: the per-build attempt
    /// counter is reset so the new intent gets the same bounded protection again.
    func triggerDeployment() async {
        guard deploymentState != .triggered, deploymentState != .deploying else {
            // REL-105-D3A (G-A2): a skipped trigger must never silently drop the
            // caller's intent. The persisted switch intent (if any) stays armed,
            // so the next triggerPendingDeploymentIfNeeded pass self-heals.
            noteDeploymentTriggerSkippedWhileInFlight()
            return
        }
        attemptLedger.resetBudget()
        beginDeploymentAttempt()
        await runDeploymentAttempt()
    }

    /// Automatic entry used by launch, preference changes and scene transitions.
    func triggerPendingDeploymentIfNeeded() async {
        guard hasPendingDeploymentIntent else { return }
        guard !persistence.bool(forKey: DeploymentRetry.automaticRetrySuppressedKey) else { return }
        guard deploymentState != .triggered, deploymentState != .deploying else { return }
        guard beginAutomaticDeploymentAttempt() else { return }
        await runDeploymentAttempt()
    }

    /// Consumes one automatic attempt for the installed build *before* any staging,
    /// hashing or librime work starts.
    ///
    /// Returns `false` when this build already used its automatic budget. The retry is
    /// then latched suppressed with `deploymentState == .failed`, which keeps the manual
    /// redeploy entry in keyboard settings and stops the launch from re-arming itself.
    /// A process killed inside the transaction can only ever consume attempts, never
    /// restore them, so the loop is bounded no matter where the kill lands.
    @discardableResult
    func beginAutomaticDeploymentAttempt() -> Bool {
        guard !attemptLedger.isAutomaticBudgetExhausted else {
            latchAutomaticRetrySuppressedForExhaustedBudget()
            return false
        }
        beginDeploymentAttempt()
        return true
    }

    /// Single pre-deploy write shared by the manual and automatic entries.
    private func beginDeploymentAttempt() {
        let attempt = attemptLedger.recordAttemptBeforeDeploy()
        Logger.shared.warning(
            "DEPLOY attempt begin build=\(attemptLedger.buildIdentifier) "
                + "attempt=\(attempt)/\(RimeDeploymentAttemptLedger.maximumAutomaticAttemptsPerBuild)",
            category: .deployment
        )
    }

    /// Last-resort latch: the build exhausted its budget but the flags still say "needs
    /// deploy". Automatic retry stops here; the manual entry stays available.
    private func latchAutomaticRetrySuppressedForExhaustedBudget() {
        persistence.set(true, forKey: DeploymentRetry.automaticRetrySuppressedKey)
        persistence.set(true, forKey: "rime_needs_deploy")
        persistence.set(false, forKey: "rime_deploying")
        persistence.set(false, forKey: "rime_deployed")
        persistence.synchronize()
        schemaManager.settings.set(true, forKey: DeploymentRetry.automaticRetrySuppressedKey)
        schemaManager.settings.set(false, forKey: "rime_deploying")
        schemaManager.settings.set(true, forKey: "rime_needs_deploy")
        schemaManager.settings.set(false, forKey: "rime_deployed")
        schemaManager.settings.synchronize()
        guard deploymentState != .deploying else { return }
        deploymentState = .failed
        deploymentLog = [String(localized: "✗ 部署失败，请在主 App 中重试")]
        Logger.shared.error(
            "DEPLOY automatic retry suppressed build=\(attemptLedger.buildIdentifier) "
                + "attempts=\(attemptLedger.attemptsForCurrentBuild)",
            category: .deployment
        )
    }

    private func runDeploymentAttempt() async {
        let attemptID = UUID()
        deploymentUIGeneration = attemptID
        deploymentState = .triggered
        deploymentLog = []
        appendDeploymentLog(String(localized: "→ 主 App 正在准备部署"))
        RimeSchemaSwitchAnchorSink.shared.emit(
            .anchor(
                .init(
                    operationID: attemptID,
                    stage: .deploymentTrigger,
                    outcome: .started,
                    requestedSchema: anchorRequestedSchema()
                )
            ),
            level: .info
        )
        deploymentState = .deploying
        appendDeploymentLog(String(localized: "→ 主 App 正在编译配置和词库…"))
        persistDeploymentInProgress()
        LaunchBreadcrumbs.record(.rimeDeployBegin)

        let succeeded = await schemaManager.deployRimeConfig()
        LaunchBreadcrumbs.record(.rimeDeployEnd, fields: succeeded ? "result=ok" : "result=failed")
        guard deploymentUIGeneration == attemptID else { return }

        if succeeded {
            // A verified deployment restores the automatic budget: the next build-level
            // intent this version creates gets the same bounded protection again.
            attemptLedger.resetBudget()
            persistence.set(false, forKey: DeploymentRetry.automaticRetrySuppressedKey)
            persistence.synchronize()
            deploymentState = .deployed
            appendDeploymentLog(String(localized: "✓ 部署成功，键盘可直接使用"))
        } else {
            // A returned failure is a completed attempt, not an interruption: the
            // in-progress marker must not survive as an orphan for the next launch.
            persistence.set(false, forKey: "rime_deploying")
            persistence.set(false, forKey: "rime_deployed")
            persistence.set(true, forKey: "rime_needs_deploy")
            persistence.set(true, forKey: DeploymentRetry.automaticRetrySuppressedKey)
            persistence.synchronize()
            schemaManager.settings.set(false, forKey: "rime_deploying")
            schemaManager.settings.set(false, forKey: "rime_deployed")
            schemaManager.settings.set(true, forKey: "rime_needs_deploy")
            schemaManager.settings.synchronize()
            deploymentState = .failed
            appendDeploymentLog(String(localized: "✗ 部署失败，请在主 App 中重试"))
        }
    }

    func triggerFuzzyDeploymentIfNeeded() async {
        await triggerPendingDeploymentIfNeeded()
    }

    func resetUserDictionary(for schemaID: String) {
        let name = displayName(forSchemaID: schemaID)
        let result = userDictionaryBackupService.resetLearningData(schemaID: schemaID, displayName: name)
        presentUserDictionaryMessage(result.message, succeeded: result.succeeded)
        guard result.succeeded else { return }

        persistence.set(true, forKey: RimeUserDictionarySettings.pendingDeployKey)
        markDeploymentNeeded(reason: String(localized: "\(name) 的学习记录已清空"))
    }

    func cancelDeployment() {
        switch deploymentState {
        case .failed:
            resetDeploymentStatus()
        case .triggered, .deploying:
            deploymentUIGeneration = UUID()
            schemaManager.cancelActiveRimeDeployment()
            // An explicit cancel is a human decision: automatic retry stops immediately
            // instead of spending the rest of the build's budget.
            markCurrentDeploymentInterrupted(
                reason: String(localized: "已取消部署，可在主 App 中重试"),
                suppressesAutomaticRetry: true
            )
        case .idle, .needsDeploy, .deployed:
            break
        }
    }

    func resetDeploymentStatus() {
        deploymentLog = []
        deploymentState = .idle
    }

    func refreshDeploymentState() {
        reconcileOrphanedInProgressDeploymentIfNeeded()
        if persistence.bool(forKey: "rime_deployed") {
            deploymentState = .deployed
            deploymentLog = [String(localized: "✓ RIME 已部署")]
        } else if persistence.bool(forKey: "rime_deploying"), schemaManager.hasLiveRimeDeployment {
            deploymentState = .deploying
        } else if persistence.bool(forKey: "rime_needs_deploy") {
            let automaticRetryStopped =
                persistence.bool(forKey: DeploymentRetry.automaticRetrySuppressedKey)
                || attemptLedger.isAutomaticBudgetExhausted
            deploymentState = automaticRetryStopped ? .failed : .needsDeploy
        }
    }

    private func boolPreference(forKey key: String, defaultValue: Bool) -> Bool {
        persistence.hasValue(forKey: key) ? persistence.bool(forKey: key) : defaultValue
    }

    private var currentFuzzySettings: RimeFuzzyPinyinSettings {
        RimeFuzzyPinyinSettings(
            enabled: fuzzyEnabled,
            zhZEnabled: fuzzyZhZEnabled,
            chCEnabled: fuzzyChCEnabled,
            shSEnabled: fuzzyShSEnabled,
            nLEnabled: fuzzyNLEnabled
        )
    }

    private var currentUserDictionarySettings: RimeUserDictionarySettings {
        RimeUserDictionarySettings(
            lunaPinyinEnabled: lunaPinyinUserDictionaryEnabled,
            rimeIceEnabled: rimeIceUserDictionaryEnabled
        )
    }

    private var currentAdvancedInputSettings: RimeAdvancedInputSettings {
        RimeAdvancedInputSettings(
            masterEnabled: advancedInputMasterEnabled,
            featureEnabled: advancedInputFeatureEnabled
        )
    }

    /// Fresh App Group has no last-good deploy. Seed one local (no-download)
    /// intent so first launch compiles the built-in Luna closure without a
    /// manual “应用并重新部署” tap.
    private func seedFirstLaunchBuiltinDeploymentIntentIfNeeded() {
        if persistence.bool(forKey: "rime_deployed") { return }
        if persistence.bool(forKey: "rime_deploying") { return }
        if persistence.bool(forKey: DeploymentRetry.automaticRetrySuppressedKey) { return }
        if hasPendingDeploymentIntent { return }
        persistence.set(true, forKey: "rime_needs_deploy")
        persistence.synchronize()
    }

    private var hasPendingDeploymentIntent: Bool {
        persistence.bool(forKey: "rime_needs_deploy")
            || persistence.bool(forKey: RimeFuzzyPinyinSettings.pendingDeployKey)
            || persistence.bool(forKey: RimeUserDictionarySettings.pendingDeployKey)
            || persistence.bool(forKey: RimeAdvancedInputSettings.pendingDeployKey)
            || schemaManager.settings.bool(forKey: RimeShuangpinDeploymentIntent.pendingDeployKey)
    }

    /// REL-105-D3A (G-A2): persists a schema-switch deployment intent without
    /// touching the in-flight deployment UI state. A trigger that is skipped
    /// because another deployment is in flight leaves this armed.
    /// Written through `schemaManager.settings` — the same store handle that
    /// `SchemaManager` clears post-deploy — so the intent has a single
    /// write/read/clear owner and stays observable in isolated test fixtures.
    private func persistSwitchDeploymentIntent() {
        schemaManager.settings.set(UUID().uuidString, forKey: RimeShuangpinDeploymentIntent.generationKey)
        schemaManager.settings.set(true, forKey: RimeShuangpinDeploymentIntent.pendingDeployKey)
        schemaManager.settings.set(false, forKey: "rime_deployed")
        schemaManager.settings.set(true, forKey: "rime_needs_deploy")
        // A switch is a new deployment intent: it may receive one automatic
        // attempt even if the previous intent failed.
        schemaManager.settings.set(false, forKey: DeploymentRetry.automaticRetrySuppressedKey)
        schemaManager.settings.synchronize()
    }

    /// Closed schema representation of the current 26-key binding for anchors.
    private func anchorRequestedSchema() -> DiagnosticEvent.SchemaSwitchSchema? {
        DiagnosticEvent.SchemaSwitchSchema(
            schemaID: schemaManager.settings.string(forKey: KeyboardLayoutSettingsKey.schemeBinding26) ?? ""
        )
    }

    /// REL-105-D3A (G-A2): WARN on the legacy pipe + a content-free anchor on
    /// the v1 journal whenever a deployment trigger is skipped because another
    /// deployment is already in flight.
    private func noteDeploymentTriggerSkippedWhileInFlight() {
        Logger.shared.warning(
            "DEPLOY trigger skipped reason=deployment_in_flight "
                + "pendingSwitch=\(schemaManager.settings.bool(forKey: RimeShuangpinDeploymentIntent.pendingDeployKey))",
            category: .deployment
        )
        RimeSchemaSwitchAnchorSink.shared.emit(
            .anchor(
                .init(
                    operationID: UUID(),
                    stage: .deploymentTrigger,
                    outcome: .skipped,
                    requestedSchema: anchorRequestedSchema(),
                    skipReason: .deploymentInFlight
                )
            ),
            level: .warning
        )
    }

    private static var backupDateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }

    private func updateFuzzyDeploymentIntent() {
        // Signature is preference-only for multi-scheme deploy (all installed letter
        // schemas receive the same managed block). Still include active schema so
        // older tests that pin schema=… keep a stable shape; any preference flip
        // invalidates regardless of which scheme is selected.
        let signature = currentFuzzySettings.deploymentSignature(activeSchemaID: "all")
        let deployedSignature = persistence.string(forKey: RimeFuzzyPinyinSettings.deployedSignatureKey)
        if signature == deployedSignature {
            let wasFuzzyPending = persistence.bool(forKey: RimeFuzzyPinyinSettings.pendingDeployKey)
            persistence.set(false, forKey: RimeFuzzyPinyinSettings.pendingDeployKey)
            if wasFuzzyPending {
                persistence.set(true, forKey: "rime_deployed")
                persistence.set(false, forKey: "rime_needs_deploy")
                deploymentState = .deployed
                deploymentLog = [String(localized: "✓ 模糊音设置与当前部署一致")]
            }
            persistence.synchronize()
            return
        }

        persistence.set(true, forKey: RimeFuzzyPinyinSettings.pendingDeployKey)
        markDeploymentNeeded(reason: String(localized: "模糊音设置已修改"))
    }

    private func updateUserDictionaryDeploymentIntent() {
        let signature = currentUserDictionarySettings.deploymentSignature()
        let deployedSignature = persistence.string(forKey: RimeUserDictionarySettings.deployedSignatureKey)
        if signature == deployedSignature {
            let wasPending = persistence.bool(forKey: RimeUserDictionarySettings.pendingDeployKey)
            persistence.set(false, forKey: RimeUserDictionarySettings.pendingDeployKey)
            if wasPending && !hasPendingDeploymentIntent {
                persistence.set(true, forKey: "rime_deployed")
                persistence.set(false, forKey: "rime_needs_deploy")
                deploymentState = .deployed
                deploymentLog = [String(localized: "✓ 候选学习设置与当前部署一致")]
            }
            persistence.synchronize()
            return
        }

        persistence.set(true, forKey: RimeUserDictionarySettings.pendingDeployKey)
        markDeploymentNeeded(reason: String(localized: "候选学习设置已修改"))
    }

    private func updateAdvancedInputDeploymentIntent() {
        let signature = currentAdvancedInputSettings.deploymentSignature(
            activeSchemaID: activeSchemaID,
            supportedFeatures: supportedAdvancedInputFeatures(for: activeSchemaID)
        )
        let deployedSignature = persistence.string(forKey: RimeAdvancedInputSettings.deployedSignatureKey)
        if signature == deployedSignature {
            let wasPending = persistence.bool(forKey: RimeAdvancedInputSettings.pendingDeployKey)
            persistence.set(false, forKey: RimeAdvancedInputSettings.pendingDeployKey)
            if wasPending && !hasPendingDeploymentIntent {
                persistence.set(true, forKey: "rime_deployed")
                persistence.set(false, forKey: "rime_needs_deploy")
                deploymentState = .deployed
                deploymentLog = [String(localized: "✓ 高级输入功能设置与当前部署一致")]
            }
            persistence.synchronize()
            return
        }

        persistence.set(true, forKey: RimeAdvancedInputSettings.pendingDeployKey)
        markDeploymentNeeded(reason: String(localized: "高级输入功能设置已修改"))
    }

    private func isUserDictionaryEnabled(for schemaID: String) -> Bool {
        switch schemaID {
        case "rime_ice":
            return rimeIceUserDictionaryEnabled
        default:
            return lunaPinyinUserDictionaryEnabled
        }
    }

    private func shouldRunAutomaticBackup(for schemaID: String) -> Bool {
        let lastRun = persistence.integer(forKey: UserDictionaryAutoBackup.lastRunKey(for: schemaID))
        guard lastRun > 0 else { return true }
        return Date().timeIntervalSince1970 - TimeInterval(lastRun) >= UserDictionaryAutoBackup.throttleInterval
    }

    private func presentUserDictionaryMessage(_ message: String, succeeded: Bool) {
        userDictionaryMessage = message
        userDictionaryMessageSucceeded = succeeded
        userDictionaryMessageVersion += 1
    }

    /// Transient keyboard-layout feedback (success / cancel / failure).
    func presentLayoutToast(_ message: String, succeeded: Bool = true) {
        layoutToastMessage = message
        layoutToastSucceeded = succeeded
        layoutToastVersion += 1
    }

    private func displayName(forSchemaID schemaID: String) -> String {
        let id = RimeSchemeCapabilityMatrix.normalizeSchemaID(schemaID)
        // PB-017 PR-3：内置双拼不在下载目录 `schemas` 里，先按内置变体解析产品名。
        if let variant = RimeShuangpinVariant.allCases.first(where: { $0.schemaID == id }) {
            return variant.displayName
        }
        if let named = schemas.first(where: { $0.schemaID == id })?.name {
            return named
        }
        switch id {
        case "rime_ice": return String(localized: "雾凇拼音")
        case "wanxiang": return String(localized: "万象拼音")
        case "luna_pinyin": return String(localized: "朙月拼音")
        default: return id
        }
    }

    private func persistDeploymentInProgress() {
        persistence.set(true, forKey: "rime_deploying")
        persistence.set(false, forKey: "rime_deployed")
        persistence.synchronize()
        schemaManager.markDeploymentInProgress()
    }

    /// Process death or an explicit cancel can leave `rime_deploying` set with
    /// no live task. Never restore a spinner that cannot be cancelled.
    ///
    /// BUG-105-APP-LAUNCH-CRASH-001: an interrupted attempt consumes one unit of the
    /// per-build budget. Retrying is still allowed until that budget is exhausted, so a
    /// single kill does not permanently wedge deployment; the third one latches the
    /// suppression and stops the loop. Interrupted state left by a build that predates the
    /// ledger (no recorded attempt at all) stays fail-closed.
    private func reconcileOrphanedInProgressDeploymentIfNeeded() {
        let persistedInProgress =
            persistence.bool(forKey: "rime_deploying") || schemaManager.isDeploymentMarkedInProgress
        guard persistedInProgress, !schemaManager.hasLiveRimeDeployment else { return }
        let attempts = attemptLedger.attemptsForCurrentBuild
        let suppressesAutomaticRetry = attempts == 0 || attemptLedger.isAutomaticBudgetExhausted
        Logger.shared.warning(
            "DEPLOY interrupted attempt recovered build=\(attemptLedger.buildIdentifier) "
                + "attempts=\(attempts) suppressAutomaticRetry=\(suppressesAutomaticRetry)",
            category: .deployment
        )
        markCurrentDeploymentInterrupted(
            reason: String(localized: "上次部署被中断，请在主 App 中重试"),
            suppressesAutomaticRetry: suppressesAutomaticRetry
        )
    }

    private func markCurrentDeploymentInterrupted(reason: String, suppressesAutomaticRetry: Bool) {
        schemaManager.markDeploymentInterrupted()
        persistence.set(false, forKey: "rime_deploying")
        persistence.set(true, forKey: "rime_needs_deploy")
        persistence.set(false, forKey: "rime_deployed")
        persistence.set(suppressesAutomaticRetry, forKey: DeploymentRetry.automaticRetrySuppressedKey)
        persistence.synchronize()
        if !suppressesAutomaticRetry {
            // Keep the mirrored handle in step: SchemaManager wrote `true` above.
            schemaManager.settings.set(false, forKey: DeploymentRetry.automaticRetrySuppressedKey)
            schemaManager.settings.synchronize()
        }
        deploymentState = .failed
        deploymentLog = ["✗ \(reason)"]
    }

    private func markDeploymentNeeded(reason: String) {
        persistence.set(false, forKey: "rime_deployed")
        persistence.set(true, forKey: "rime_needs_deploy")
        // A preference change is a new deployment intent, so it may receive
        // one automatic attempt even if the previous intent failed.
        persistence.set(false, forKey: DeploymentRetry.automaticRetrySuppressedKey)
        persistence.synchronize()
        deploymentState = .needsDeploy
        deploymentLog = [String(localized: "→ \(reason)，应用完成后生效")]
    }

    private func appendDeploymentLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        deploymentLog.append("[\(formatter.string(from: Date()))] \(message)")
    }
}

enum NineKeyLayoutEntry: Equatable {
    case existingFogFlow
    case persistLayoutKeepingBinding
    case enableInstalledScheme(String)
}
