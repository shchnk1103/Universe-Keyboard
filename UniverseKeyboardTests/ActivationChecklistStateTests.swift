import XCTest

@testable import Universe_Keyboard

@MainActor
final class ActivationChecklistStateTests: XCTestCase {
    private func baseState(
        keyboardAdded: Bool = false,
        fullAccess: ActivationChecklistState.FullAccessPresentation = .unknown,
        fullAccessDeferred: Bool = false,
        activeSchemaID: String = ActivationChecklistState.builtinSchemaID,
        activeSchemaInstalled: Bool = false,
        rimeDeployed: Bool = false,
        isDeploying: Bool = false,
        deploymentFailed: Bool = false,
        firstInput: Bool = false
    ) -> ActivationChecklistState {
        ActivationChecklistState(
            keyboardAddedAffirmed: keyboardAdded,
            fullAccess: fullAccess,
            fullAccessDeferred: fullAccessDeferred,
            activeSchemaID: activeSchemaID,
            activeSchemaInstalled: activeSchemaInstalled,
            rimeDeployed: rimeDeployed,
            isDeploying: isDeploying,
            deploymentFailed: deploymentFailed,
            firstInputAffirmed: firstInput
        )
    }

    func testNextStepStartsAtAddKeyboard() {
        let state = baseState()
        XCTAssertEqual(state.nextStep, .addKeyboard)
        XCTAssertFalse(state.isFullyActivated)
    }

    func testProgressesThroughFullAccessAndResources() {
        var state = baseState(keyboardAdded: true)
        XCTAssertEqual(state.nextStep, .fullAccess)

        state.fullAccess = .userAffirmed
        XCTAssertEqual(state.nextStep, .prepareResources)

        // Deploy alone is not enough — active scheme must be installed.
        state.rimeDeployed = true
        XCTAssertEqual(state.nextStep, .prepareResources)

        state.activeSchemaInstalled = true
        XCTAssertEqual(state.nextStep, .firstInput)

        state.firstInputAffirmed = true
        XCTAssertNil(state.nextStep)
        XCTAssertTrue(state.isFullyActivated)
    }

    func testDeferredFullAccessYieldsToResourcesAndFirstInputThenReturns() {
        var state = baseState(
            keyboardAdded: true,
            fullAccessDeferred: true
        )

        XCTAssertEqual(state.nextStep, .prepareResources)
        XCTAssertFalse(state.isStepComplete(.fullAccess))
        XCTAssertEqual(state.statusTitle(for: .fullAccess), String(localized: "已暂缓，待完成"))

        state.activeSchemaInstalled = true
        state.rimeDeployed = true
        XCTAssertEqual(state.nextStep, .firstInput)

        state.firstInputAffirmed = true
        XCTAssertEqual(state.nextStep, .fullAccess)
        XCTAssertFalse(state.isFullyActivated)
        XCTAssertTrue(state.shouldMarkHelpEntryIncomplete)
        XCTAssertTrue(state.shouldOfferGuideSession)
    }

    func testSharedDataFailureOverridesFullAccessDeferral() {
        let state = baseState(
            keyboardAdded: true,
            fullAccess: .sharedDataUnavailable,
            fullAccessDeferred: true
        )

        XCTAssertEqual(state.nextStep, .fullAccess)
        XCTAssertEqual(state.statusTitle(for: .fullAccess), String(localized: "共享数据不可用"))
    }

    func testResourcesRequireInstalledActiveSchemaAndDeploy() {
        let incomplete = baseState(
            keyboardAdded: true,
            fullAccess: .userAffirmed,
            activeSchemaID: ActivationChecklistState.recommendedSchemaID,
            activeSchemaInstalled: false,
            rimeDeployed: true
        )
        XCTAssertFalse(incomplete.isResourcesReadyForProgress)
        XCTAssertEqual(incomplete.statusTitle(for: .prepareResources), String(localized: "方案未安装"))

        let notDeployed = baseState(
            keyboardAdded: true,
            fullAccess: .userAffirmed,
            activeSchemaID: ActivationChecklistState.recommendedSchemaID,
            activeSchemaInstalled: true,
            rimeDeployed: false
        )
        XCTAssertFalse(notDeployed.isResourcesReadyForProgress)
        XCTAssertEqual(notDeployed.statusTitle(for: .prepareResources), String(localized: "待部署"))

        let ready = baseState(
            keyboardAdded: true,
            fullAccess: .userAffirmed,
            activeSchemaID: ActivationChecklistState.recommendedSchemaID,
            activeSchemaInstalled: true,
            rimeDeployed: true
        )
        XCTAssertTrue(ready.isResourcesReadyForProgress)
        XCTAssertEqual(ready.statusTitle(for: .prepareResources), String(localized: "已就绪"))
    }

    func testSharedDataUnavailableBlocksFullAccessProgress() {
        let state = baseState(
            keyboardAdded: true,
            fullAccess: .sharedDataUnavailable,
            activeSchemaInstalled: true,
            rimeDeployed: true
        )
        XCTAssertEqual(state.nextStep, .fullAccess)
        XCTAssertFalse(state.isFullAccessSatisfiedForProgress)
        XCTAssertEqual(state.statusTitle(for: .fullAccess), String(localized: "共享数据不可用"))
    }

    func testUserAffirmedFullAccessIsWeakButProgressable() {
        let state = baseState(
            keyboardAdded: true,
            fullAccess: .userAffirmed,
            activeSchemaInstalled: true,
            rimeDeployed: true
        )
        XCTAssertTrue(state.isFullAccessSatisfiedForProgress)
        XCTAssertEqual(state.statusTitle(for: .fullAccess), String(localized: "已按你的确认开启"))
        XCTAssertEqual(state.nextStep, .firstInput)
    }

    func testDeploymentInProgressIsNotReady() {
        let state = baseState(
            keyboardAdded: true,
            fullAccess: .sharedCapabilityOK,
            activeSchemaInstalled: true,
            rimeDeployed: false,
            isDeploying: true
        )
        XCTAssertEqual(state.nextStep, .prepareResources)
        XCTAssertEqual(state.statusTitle(for: .prepareResources), String(localized: "准备中"))
    }

    func testCanonicalCopyBoundariesRemainNonEmpty() {
        XCTAssertFalse(ActivationCopy.systemLimitation.isEmpty)
        XCTAssertFalse(ActivationCopy.degradedBasicTyping.isEmpty)
        XCTAssertFalse(ActivationCopy.fullAccessNotUpload.isEmpty)
        XCTAssertEqual(ActivationCopy.keyboardDisplayName, "Universe Keyboard")
        XCTAssertFalse(ActivationCopy.degradedBasicTyping.contains("必须"))
        // 降级提示必须点明「按键震动等共享反馈」可能不可用，而不是只写基本输入。
        XCTAssertEqual(
            ActivationCopy.degradedBasicTyping,
            String(localized: "未开启完全访问时，基本输入通常仍可用；按键震动等共享反馈及其他共享功能可能不可用或不可靠。")
        )
        XCTAssertEqual(ActivationChecklistState.recommendedSchemaID, "rime_ice")
    }

    func testWelcomePresentationKeysAndCopyAreBound() {
        XCTAssertEqual(
            ActivationPresentationStorage.welcomeSeenKey,
            "activation_welcome_seen"
        )
        XCTAssertEqual(
            ActivationPresentationStorage.fullAccessDeferredKey,
            "activation_full_access_deferred"
        )
        XCTAssertFalse(ActivationCopy.welcomeStartTitle.isEmpty)
        XCTAssertFalse(ActivationCopy.welcomeSkipTitle.isEmpty)
        XCTAssertFalse(ActivationCopy.welcomeHeadline.isEmpty)
        XCTAssertFalse(ActivationCopy.systemLimitation.contains("必须开启完全访问"))
        XCTAssertFalse(ActivationCopy.fullAccessDeferTitle.isEmpty)
        XCTAssertEqual(
            ActivationCopy.fullAccessDeferHint,
            String(localized: "不会标记为已开启；将继续准备输入方案，完成其他步骤后会再次提示。")
        )
    }

    func testHelpMarkerVisibleWhileActivationIncomplete() {
        let state = baseState()
        XCTAssertTrue(state.shouldMarkHelpEntryIncomplete)
        XCTAssertTrue(state.shouldOfferGuideSession)
    }

    func testHelpMarkerHiddenWhenFullyActivatedAndHealthy() {
        let state = baseState(
            keyboardAdded: true,
            fullAccess: .userAffirmed,
            activeSchemaInstalled: true,
            rimeDeployed: true,
            firstInput: true
        )
        XCTAssertTrue(state.isFullyActivated)
        XCTAssertFalse(state.shouldMarkHelpEntryIncomplete)
        XCTAssertFalse(state.shouldOfferGuideSession)
    }

    func testHelpMarkerReturnsWhenSharedDataUnavailable() {
        let state = baseState(
            keyboardAdded: true,
            fullAccess: .sharedDataUnavailable,
            activeSchemaInstalled: true,
            rimeDeployed: true,
            firstInput: true
        )
        XCTAssertFalse(state.isFullyActivated)
        XCTAssertTrue(state.shouldMarkHelpEntryIncomplete)
        XCTAssertTrue(state.shouldOfferGuideSession)
    }

    func testHelpMarkerReturnsWhenDeploymentFailed() {
        let state = baseState(
            keyboardAdded: true,
            fullAccess: .sharedCapabilityOK,
            activeSchemaInstalled: true,
            rimeDeployed: false,
            deploymentFailed: true,
            firstInput: true
        )
        XCTAssertEqual(state.nextStep, .prepareResources)
        XCTAssertTrue(state.shouldMarkHelpEntryIncomplete)
        XCTAssertTrue(state.shouldOfferGuideSession)
    }

    func testHelpSettingsEntryCopyDoesNotImplyProgressReset() {
        XCTAssertFalse(ActivationCopy.settingsHelpEntryTitle.isEmpty)
        XCTAssertEqual(
            ActivationCopy.settingsHelpEntrySubtitle,
            String(localized: "重看启用步骤，不会清除进度")
        )
        XCTAssertEqual(
            ActivationCopy.reReadOnlyBanner,
            String(localized: "这是已完成的启用说明，不会清除你的确认进度或部署状态。")
        )
        XCTAssertEqual(ActivationCopy.reReadFromStartTitle, String(localized: "从第一步开始"))
        XCTAssertEqual(
            ActivationCopy.reReadFromStartHint,
            String(localized: "按添加键盘、完全访问、准备方案、试用输入的顺序，再看一遍首次启用的操作指引。")
        )
        XCTAssertFalse(ActivationCopy.reReadContinueTitle.isEmpty)
        XCTAssertEqual(ActivationCopy.reReadBackToManualTitle, String(localized: "回到说明书"))
    }

    func testTipCopyDoesNotEmbedFullPrivacyPolicyOrFAHardRequirement() {
        XCTAssertFalse(ActivationCopy.fullAccessPurpose.contains("隐私政策"))
        XCTAssertFalse(ActivationCopy.mainAppPreparesResources.contains("必须开启完全访问"))
        XCTAssertFalse(ActivationCopy.nextActionTitle(for: .firstInput).contains("必须"))
    }

    func testJ3CopyPointsToInlinePrepareNotOnlySettings() {
        XCTAssertEqual(
            ActivationCopy.nextActionTitle(for: .prepareResources),
            String(localized: "在下方选择方案并完成部署")
        )
        XCTAssertFalse(ActivationCopy.resourcesActivateAndDeploy.isEmpty)
    }

    func testFirstInputCopyAllowsAnyContentInSheet() {
        XCTAssertEqual(
            ActivationCopy.nextActionTitle(for: .firstInput),
            String(localized: "在本页试用输入，任意内容均可")
        )
        XCTAssertFalse(ActivationCopy.firstInputTryCTA.isEmpty)
        XCTAssertFalse(ActivationCopy.firstInputTryHint.contains("搜索页"))
        XCTAssertEqual(
            ActivationCopy.firstInputExample,
            String(localized: "示例（可选）：输入「你好」或设置名如「模糊」。不必与示例一致。")
        )
        XCTAssertEqual(
            ActivationCopy.guideDeferHint,
            String(localized: "不会标记为已完成；可从设置右上角问号继续，下次启动也会再次出现。")
        )
        XCTAssertFalse(ActivationCopy.helpEntryIncompleteValue.isEmpty)
    }

    func testSettingsSearchCatalogMatchesKeywords() {
        let layout = SettingsSearchCatalog.matches(query: "9键")
        XCTAssertTrue(layout.contains(where: { $0.destination == .keyboardLayout }))
        let fuzzy = SettingsSearchCatalog.matches(query: "模糊")
        XCTAssertTrue(fuzzy.contains(where: { $0.destination == .fuzzyPinyin }))
        XCTAssertTrue(SettingsSearchCatalog.matches(query: "   ").isEmpty)
        XCTAssertTrue(
            SettingsSearchCatalog.matches(query: "关于").contains(where: { $0.destination == .about })
        )
        XCTAssertTrue(
            SettingsSearchCatalog.matches(query: "小红书").contains(where: { $0.destination == .about })
        )
        XCTAssertTrue(
            SettingsSearchCatalog.matches(query: "开源").contains(
                where: { $0.destination == .openSource }
            )
        )
        XCTAssertTrue(
            SettingsSearchCatalog.matches(query: "隐私").contains(where: { $0.destination == .privacy })
        )
    }
}
