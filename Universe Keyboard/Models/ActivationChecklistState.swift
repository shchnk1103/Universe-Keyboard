import Foundation

/// Presentation-only keys for activation Help packaging (`PD-HELP-TIPKIT-001`).
/// Separate from checklist affirmations — Welcome-seen is not activation success.
nonisolated enum ActivationPresentationStorage {
    /// Soft first-run Welcome has been shown and dismissed (Start, Skip, or swipe).
    static let welcomeSeenKey = "activation_welcome_seen"
    /// Full Access was intentionally deferred for this pass through the guide.
    /// This changes presentation order only; it never marks Full Access complete.
    static let fullAccessDeferredKey = "activation_full_access_deferred"
}

/// Pure activation checklist state for Guide onboarding.
///
/// Product source: `docs/ONBOARDING_ACTIVATION.md`.
/// The main App must not invent a live Extension Full Access flag; observation and
/// weak user affirmations are modeled separately.
///
/// Marked `nonisolated` so unit tests can read the same pure model without
/// MainActor hops.
nonisolated struct ActivationChecklistState: Equatable, Sendable {
    enum Step: Int, CaseIterable, Equatable, Sendable {
        case addKeyboard
        case fullAccess
        case prepareResources
        case firstInput
    }

    enum FullAccessPresentation: Equatable, Sendable {
        case unknown
        case userAffirmed
        case sharedDataUnavailable
        case sharedCapabilityOK
    }

    /// Recommended first-run scheme (`PD-HELP-J3-RESOURCES-001`).
    static let recommendedSchemaID = "rime_ice"
    static let builtinSchemaID = "luna_pinyin"

    var keyboardAddedAffirmed: Bool
    var fullAccess: FullAccessPresentation
    /// Lets J3/J4 remain reachable while Full Access stays visibly incomplete.
    var fullAccessDeferred = false
    /// Active keyboard schema id (`rime_active_schema`).
    var activeSchemaID: String
    /// Whether the **active** schema is installed on device.
    var activeSchemaInstalled: Bool
    var rimeDeployed: Bool
    var isDeploying: Bool
    var deploymentFailed: Bool
    var firstInputAffirmed: Bool

    /// Next guided step. Full Access may yield once to J3/J4, then returns as
    /// the final incomplete step. An observed shared-data failure always wins.
    var nextStep: Step? {
        if !keyboardAddedAffirmed { return .addKeyboard }
        if fullAccess == .sharedDataUnavailable { return .fullAccess }
        if !isFullAccessSatisfiedForProgress, !fullAccessDeferred { return .fullAccess }
        if !isResourcesReadyForProgress { return .prepareResources }
        if !firstInputAffirmed { return .firstInput }
        if !isFullAccessSatisfiedForProgress { return .fullAccess }
        return nil
    }

    var isFullyActivated: Bool {
        nextStep == nil
    }

    /// Incomplete / recovery marker on Settings **？**, and next-process auto-present.
    /// (`PD-HELP-GUIDE-SHEET-001` F1; replaces Help-tab visibility.)
    var shouldMarkHelpEntryIncomplete: Bool {
        if nextStep != nil { return true }
        if fullAccess == .sharedDataUnavailable { return true }
        if deploymentFailed { return true }
        if isDeploying { return true }
        if !rimeDeployed { return true }
        if !activeSchemaInstalled { return true }
        return false
    }

    /// Auto-present the activation sheet on the next main-App process launch.
    var shouldOfferGuideSession: Bool { shouldMarkHelpEntryIncomplete }

    /// Full Access step is complete only when not blocked by shared-data failure
    /// and either user-affirmed or positively observed.
    var isFullAccessSatisfiedForProgress: Bool {
        switch fullAccess {
        case .sharedDataUnavailable:
            return false
        case .userAffirmed, .sharedCapabilityOK:
            return true
        case .unknown:
            return false
        }
    }

    /// J3 complete: active scheme installed + deploy succeeded, not failed/in-progress.
    /// (`PD-HELP-J3-RESOURCES-001`)
    var isResourcesReadyForProgress: Bool {
        activeSchemaInstalled
            && rimeDeployed
            && !deploymentFailed
            && !isDeploying
    }

    func statusTitle(for step: Step) -> String {
        switch step {
        case .addKeyboard:
            return keyboardAddedAffirmed ? String(localized: "已确认添加") : String(localized: "待完成")
        case .fullAccess:
            switch fullAccess {
            case .unknown:
                return fullAccessDeferred ? String(localized: "已暂缓，待完成") : String(localized: "待完成")
            case .userAffirmed:
                return String(localized: "已按你的确认开启")
            case .sharedDataUnavailable:
                return String(localized: "共享数据不可用")
            case .sharedCapabilityOK:
                return String(localized: "共享能力可用")
            }
        case .prepareResources:
            if isDeploying { return String(localized: "准备中") }
            if deploymentFailed { return String(localized: "准备失败") }
            if !activeSchemaInstalled { return String(localized: "方案未安装") }
            if !rimeDeployed { return String(localized: "待部署") }
            return String(localized: "已就绪")
        case .firstInput:
            return firstInputAffirmed ? String(localized: "已确认") : String(localized: "待验证")
        }
    }

    func isStepComplete(_ step: Step) -> Bool {
        switch step {
        case .addKeyboard:
            return keyboardAddedAffirmed
        case .fullAccess:
            return isFullAccessSatisfiedForProgress
        case .prepareResources:
            return isResourcesReadyForProgress
        case .firstInput:
            return firstInputAffirmed
        }
    }
}

/// Canonical activation copy. `nonisolated` so Sheet 恢复引导与清单视图可共享同一份字符串。
nonisolated enum ActivationCopy {
    static let valueLocal = String(localized: "本地 RIME 中文输入，在设备上完成。")
    static let privacyNoUpload = String(localized: "输入内容、候选与上下文不会上传给开发者。")
    static let fullAccessPurpose =
        String(localized: "「允许完全访问」用于访问主 App 与键盘共享的本地数据（方案、设置、本地学习等）。")
    static let fullAccessNotUpload = String(localized: "不用于把按键发送到服务器，也不用于广告跟踪。")
    static let systemLimitation =
        String(localized: "系统不允许 App 代替你添加键盘或打开完全访问，需要你在「设置」中完成。")
    static let degradedBasicTyping =
        String(localized: "未开启完全访问时，基本输入通常仍可用；按键震动等共享反馈及其他共享功能可能不可用或不可靠。")
    static let fullAccessDeferTitle = String(localized: "稍后再开启")
    static let fullAccessDeferHint =
        String(localized: "不会标记为已开启；将继续准备输入方案，完成其他步骤后会再次提示。")
    static let mainAppPreparesResources =
        String(localized: "输入方案由主 App 准备；键盘扩展不会在输入时自行部署。")
    static let fallbackNotReady =
        String(localized: "若候选异常有限，可能处于安全降级模式，不代表所选方案已完全就绪。")
    static let liveStateUnknown =
        String(localized: "主 App 无法在键盘运行前始终得知完全访问的实时状态；请以实际能否使用共享功能为准。")

    static let keyboardDisplayName = "Universe Keyboard"

    /// Soft Welcome primary CTA (`PD-HELP-TIPKIT-001` P1).
    static let welcomeStartTitle = String(localized: "开始设置")
    /// Soft Welcome / incomplete-sheet defer — not activation success (`F2`).
    static let welcomeSkipTitle = String(localized: "稍后再说")
    static let guideDeferHint = String(localized: "不会标记为已完成；可从设置右上角问号继续，下次启动也会再次出现。")
    static let welcomeHeadline = String(localized: "启用 Universe Keyboard")

    /// Settings toolbar **？** accessibility name (`PD-HELP-GUIDE-SHEET-001` F3).
    static let settingsHelpEntryTitle = String(localized: "使用帮助与启用指南")
    static let settingsHelpEntrySubtitle = String(localized: "重看启用步骤，不会清除进度")
    static let helpEntryIncompleteValue = String(localized: "启用未完成")
    static let helpEntryCompleteValue = String(localized: "可重看启用步骤")
    /// Completed-manual banner (`PD-HELP-GUIDE-SHEET-001` re-read, not reset).
    static let reReadOnlyBanner =
        String(localized: "这是已完成的启用说明，不会清除你的确认进度或部署状态。")
    static let reReadFromStartTitle = String(localized: "从第一步开始")
    static let reReadFromStartHint =
        String(localized: "按添加键盘、完全访问、准备方案、试用输入的顺序，再看一遍首次启用的操作指引。")
    static let reReadContinueTitle = String(localized: "查看下一步")
    static let reReadBackToManualTitle = String(localized: "回到说明书")

    static let resourcesRecommendRimeIce = String(localized: "推荐使用雾凇拼音（开源方案，需接受许可证后下载）。")
    static let resourcesSelectThenPrepare = String(localized: "点选一个方案后，按提示完成许可证、下载与部署。")
    static let resourcesViewLicenseAndDownload = SchemeLicenseDownloadCopy.viewAndDownload
    static let resourcesAcceptLicenseAndDownload = SchemeLicenseDownloadCopy.agreeAndDownload
    static let resourcesActivateAndDeploy = String(localized: "设为当前方案并部署")
    static let resourcesOpenFullSettings = String(localized: "在设置中管理全部方案")

    static func title(for step: ActivationChecklistState.Step) -> String {
        switch step {
        case .addKeyboard: return String(localized: "添加键盘")
        case .fullAccess: return String(localized: "允许完全访问")
        case .prepareResources: return String(localized: "准备输入资源")
        case .firstInput: return String(localized: "试一次输入")
        }
    }

    static func nextActionTitle(for step: ActivationChecklistState.Step) -> String {
        switch step {
        case .addKeyboard: return String(localized: "打开设置，添加键盘")
        case .fullAccess: return String(localized: "打开设置，开启完全访问")
        case .prepareResources: return String(localized: "在下方选择方案并完成部署")
        case .firstInput: return String(localized: "在本页试用输入，任意内容均可")
        }
    }

    static let firstInputTryCTA = String(localized: "在此试用输入")
    static let firstInputTryHint =
        String(localized: "请用地球键切换到 \(keyboardDisplayName)，在下方输入任意内容即可。")
    static let firstInputExample =
        String(localized: "示例（可选）：输入「你好」或设置名如「模糊」。不必与示例一致。")

    static func displayName(forSchemaID schemaID: String) -> String {
        switch schemaID {
        case "rime_ice": return String(localized: "雾凇拼音")
        case "luna_pinyin": return String(localized: "朙月拼音")
        default: return schemaID
        }
    }
}
