import KeyboardPreviewUI
import UIKit
import XCTest

@testable import KeyboardCore

/// Real-device regressions: layout toggle must leave a visible non-empty key
/// grid, and 简繁 must set the live engine option and show that state.
nonisolated final class QuickMenuDeviceRegressionTests: XCTestCase {
    @MainActor
    func testLayoutSwitchRestoresVisibleNonEmptyKeyRows() throws {
        let suite = "uk.quickmenu.layout.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(KeyboardLayoutStyle.nineKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)

        let sut = KeyboardViewController()
        sut.sharedDefaults = defaults
        sut.loadViewIfNeeded()
        let probe = QuickMenuOptionProbe()
        probe.runtimeSelection = RimeRuntimeSelection(
            baseSchemaID: "luna_pinyin", layoutStyle: .nineKey, t9ReadinessMatched: true)
        sut.controller.isResponsiveRimePipelineEnabled = false
        sut.controller.isThreadAffineRimeOwnerEnabled = false
        sut.controller.rimeEngine = probe
        sut.controller.quickMenuSessionCommandConsumer = RimeSessionCommandGateway(controller: sut.controller)
        sut.cachedLayoutStyle = .nineKey
        sut.cachedT9ReadinessMatched = true
        sut.controller.usesT9InputSemantics = true
        sut.view.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
        sut.keyboardRowHeightSource = { 45 }
        sut.keyboardHeightGeometrySource = { .init(screenHeight: 844, isLandscape: false) }
        sut.prepareKeyboardHeightForAppearance()
        sut.installPreferredKeyboardHeight()
        sut.installKeyboardUIIfNeeded()
        let before = visibleKeyButtons(in: sut.rootStack)
        XCTAssertFalse(before.isEmpty)

        sut.presentQuickMenu()
        XCTAssertEqual(sut.quickMenuState, .menuOpening)
        XCTAssertTrue(visibleKeyButtons(in: sut.rootStack).isEmpty, "covered key rows hide while the menu is open")

        sut.handleQuickMenuRowTap(.layoutToggle)

        XCTAssertEqual(sut.quickMenuState, .idle)
        XCTAssertFalse(sut.rootStack.isHidden)
        XCTAssertEqual(sut.rootStack.alpha, 1, accuracy: 0.001)
        XCTAssertTrue(sut.rootStack.isUserInteractionEnabled)
        XCTAssertFalse(sut.rootStack.arrangedSubviews.isEmpty)
        let after = visibleKeyButtons(in: sut.rootStack)
        XCTAssertFalse(after.isEmpty, "26/9 key rows must be visible after the layout toggle")
        XCTAssertTrue(after.allSatisfy { $0.isUserInteractionEnabled && $0.alpha == 1 })
        XCTAssertEqual(
            defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            KeyboardLayoutStyle.twentySixKey.rawValue)
        XCTAssertNil(find("quickMenu.row.layoutToggle", in: sut.view))

        sut.presentQuickMenu()
        sut.handleQuickMenuRowTap(.layoutToggle)
        XCTAssertEqual(sut.quickMenuState, .idle)
        XCTAssertFalse(
            visibleKeyButtons(in: sut.rootStack).isEmpty, "key rows must remain visible on the return switch")
        XCTAssertEqual(
            defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            KeyboardLayoutStyle.nineKey.rawValue)
    }

    @MainActor
    func testLayoutSwitchReselectsTheResolvedSchema() throws {
        let suite = "uk.quickmenu.schema.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(KeyboardLayoutStyle.nineKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        sut.cachedLayoutStyle = .nineKey
        let probe = QuickMenuOptionProbe()
        probe.runtimeSelection = RimeRuntimeSelection(
            baseSchemaID: "luna_pinyin", layoutStyle: .nineKey, t9ReadinessMatched: false)
        sut.controller.isResponsiveRimePipelineEnabled = false
        sut.controller.isThreadAffineRimeOwnerEnabled = false
        sut.controller.rimeEngine = probe
        sut.controller.quickMenuSessionCommandConsumer = RimeSessionCommandGateway(controller: sut.controller)

        sut.presentQuickMenu()
        sut.handleQuickMenuRowTap(.layoutToggle)

        XCTAssertEqual(probe.schemaSelections, ["luna_pinyin"])
        XCTAssertEqual(
            defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            KeyboardLayoutStyle.twentySixKey.rawValue)
        XCTAssertEqual(sut.quickMenuState, .idle)
        XCTAssertFalse(visibleKeyButtons(in: sut.rootStack).isEmpty)
    }

    @MainActor
    func testLayoutSwitchRollsBackWhenSchemaSelectionFails() throws {
        let suite = "uk.quickmenu.schema.fail.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(KeyboardLayoutStyle.nineKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        sut.cachedLayoutStyle = .nineKey
        let probe = QuickMenuOptionProbe()
        probe.acceptSchema = false
        sut.controller.isResponsiveRimePipelineEnabled = false
        sut.controller.isThreadAffineRimeOwnerEnabled = false
        sut.controller.rimeEngine = probe
        sut.controller.quickMenuSessionCommandConsumer = RimeSessionCommandGateway(controller: sut.controller)

        sut.presentQuickMenu()
        sut.handleQuickMenuRowTap(.layoutToggle)

        XCTAssertEqual(probe.schemaSelections, ["luna_pinyin"])
        XCTAssertEqual(
            defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            KeyboardLayoutStyle.nineKey.rawValue)
        XCTAssertEqual(sut.cachedLayoutStyle, .nineKey)
        XCTAssertFalse(visibleKeyButtons(in: sut.rootStack).isEmpty)
    }

    @MainActor
    func testStaleLayoutSchemaResultDoesNotRollBackANewerSwitch() throws {
        let suite = "uk.quickmenu.schema.stale.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(KeyboardLayoutStyle.twentySixKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        sut.cachedLayoutStyle = .twentySixKey
        let probe = QuickMenuOptionProbe()
        probe.runtimeSelection = RimeRuntimeSelection(
            baseSchemaID: "luna_pinyin", layoutStyle: .twentySixKey, t9ReadinessMatched: false)
        sut.controller.isResponsiveRimePipelineEnabled = false
        sut.controller.isThreadAffineRimeOwnerEnabled = false
        sut.controller.rimeEngine = probe
        sut.controller.quickMenuSessionCommandConsumer = RimeSessionCommandGateway(controller: sut.controller)
        sut.presentQuickMenu()
        sut.handleQuickMenuRowTap(.layoutToggle)
        XCTAssertEqual(
            defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            KeyboardLayoutStyle.nineKey.rawValue)
        sut.applyQuickMenuLayoutSchemaResult(succeeded: false, generation: 0)
        XCTAssertEqual(
            defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            KeyboardLayoutStyle.nineKey.rawValue)
    }

    @MainActor
    func testSimplificationPreferenceReappliesAcrossSessionRecreation() throws {
        let suite = "uk.quickmenu.simplification.recreate.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = try installedKeyboard()
        first.sharedDefaults = defaults
        let firstProbe = QuickMenuOptionProbe()
        firstProbe.runtimeSelection = RimeRuntimeSelection(
            baseSchemaID: "luna_pinyin", layoutStyle: .twentySixKey, t9ReadinessMatched: false)
        first.controller.isResponsiveRimePipelineEnabled = false
        first.controller.isThreadAffineRimeOwnerEnabled = false
        first.controller.rimeEngine = firstProbe
        first.controller.quickMenuSessionCommandConsumer = RimeSessionCommandGateway(controller: first.controller)
        first.presentQuickMenu()
        first.handleQuickMenuRowTap(.simplification)
        XCTAssertEqual(defaults.bool(forKey: "rime_simplification"), true)

        let second = try installedKeyboard()
        second.sharedDefaults = defaults
        let secondProbe = QuickMenuOptionProbe()
        secondProbe.runtimeSelection = RimeRuntimeSelection(
            baseSchemaID: "luna_pinyin", layoutStyle: .twentySixKey, t9ReadinessMatched: false)
        second.controller.isResponsiveRimePipelineEnabled = false
        second.controller.isThreadAffineRimeOwnerEnabled = false
        second.controller.rimeEngine = secondProbe
        second.controller.quickMenuSessionCommandConsumer = RimeSessionCommandGateway(controller: second.controller)
        XCTAssertEqual(second.reapplyStoredSimplificationPreference(), .confirmed(true))
        XCTAssertEqual(secondProbe.optionWrites["zh_hans"], true)
        XCTAssertEqual(secondProbe.getOption("zh_hans"), .confirmed(true))
    }

    @MainActor
    func testPresentQuickMenuKeepsCoveredRowsUnhiddenAtFullHeight() throws {
        let sut = try installedKeyboard()
        sut.view.layoutIfNeeded()
        sut.presentQuickMenu()
        sut.view.layoutIfNeeded()

        XCTAssertGreaterThan(sut.rootStack.bounds.height, 200)
        let panel = try XCTUnwrap(findQuickMenuPanel(in: sut.view))
        XCTAssertGreaterThan(panel.bounds.height, 150)
        let covered = coveredKeyRows(in: sut)
        XCTAssertFalse(covered.isEmpty)
        for row in covered {
            XCTAssertEqual(row.alpha, 0, accuracy: 0.001)
            XCTAssertFalse(row.isHidden)
            XCTAssertFalse(row.isUserInteractionEnabled)
        }

        sut.forceDismissQuickMenu()
        sut.view.layoutIfNeeded()
        XCTAssertGreaterThan(sut.rootStack.bounds.height, 200)
        for row in covered {
            XCTAssertFalse(row.isHidden)
            XCTAssertEqual(row.alpha, 1, accuracy: 0.001)
            XCTAssertTrue(row.isUserInteractionEnabled)
        }
    }

    @MainActor
    func testPresentQuickMenuZerosCoveredKeyShadowsOnTwentySixKey() throws {
        let suite = "uk.quickmenu.shadow.26.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(
            KeyboardLayoutStyle.twentySixKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)

        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        sut.cachedLayoutStyle = .twentySixKey
        sut.cachedT9ReadinessMatched = false
        sut.controller.usesT9InputSemantics = false
        sut.installKeyboardUIIfNeeded()
        sut.view.layoutIfNeeded()

        let covered = coveredKeyRows(in: sut)
        XCTAssertFalse(covered.isEmpty)
        let keysBefore = covered.flatMap(allKeyButtons(in:))
        XCTAssertFalse(keysBefore.isEmpty)
        let characterOrSpaceBefore = keysBefore.filter {
            $0.visualStyle == .character || $0.visualStyle == .space
        }
        XCTAssertFalse(characterOrSpaceBefore.isEmpty)
        XCTAssertTrue(
            characterOrSpaceBefore.contains { $0.layer.shadowOpacity > 0 },
            "styler must apply character/space shadows before the menu opens")

        sut.presentQuickMenu()
        sut.view.layoutIfNeeded()

        let keysWhileOpen = covered.flatMap(allKeyButtons(in:))
        XCTAssertFalse(keysWhileOpen.isEmpty)
        for key in keysWhileOpen {
            XCTAssertEqual(
                key.layer.shadowOpacity, 0, accuracy: 0.001,
                "covered key shadows must clear while Quick Menu is open")
            XCTAssertEqual(
                key.layer.borderWidth, 0, accuracy: 0.001,
                "covered key borders must clear while Quick Menu is open")
        }

        sut.forceDismissQuickMenu()
        sut.view.layoutIfNeeded()

        let keysAfter = covered.flatMap(allKeyButtons(in:))
        let characterOrSpaceAfter = keysAfter.filter {
            $0.visualStyle == .character || $0.visualStyle == .space
        }
        XCTAssertFalse(characterOrSpaceAfter.isEmpty)
        for key in characterOrSpaceAfter {
            XCTAssertEqual(
                key.layer.shadowOpacity, 0.18, accuracy: 0.001,
                "character/space keys must restore styler shadowOpacity")
        }
    }

    // MARK: - BUG-107: quick-menu surface backing

    /// BUG-107-QUICKMENU-BACKING-001: the clear panel must paint a backing that
    /// matches the keyboard surface, or the strip between the candidate bar and
    /// the tile row reads as a dark band above the four tiles.
    @MainActor
    func testPresentQuickMenuInstallsSurfaceBackingOnTwentySixKey() throws {
        try assertQuickMenuBacksWithKeyboardSurface(layout: .twentySixKey)
    }

    @MainActor
    func testPresentQuickMenuInstallsSurfaceBackingOnNineKey() throws {
        try assertQuickMenuBacksWithKeyboardSurface(layout: .nineKey)
    }

    @MainActor
    private func assertQuickMenuBacksWithKeyboardSurface(layout: KeyboardLayoutStyle) throws {
        let suite = "uk.quickmenu.backing.\(layout.rawValue).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(layout.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        defaults.set(false, forKey: SeasonalTheme.storageKey)
        KeyboardKeyStyler.seasonalContext = .disabled

        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        sut.cachedLayoutStyle = layout
        sut.cachedT9ReadinessMatched = layout == .nineKey
        sut.controller.usesT9InputSemantics = layout == .nineKey
        sut.installKeyboardUIIfNeeded()
        sut.view.layoutIfNeeded()
        // The surface tint is only painted while the Liquid Glass material is
        // on, so pin the flag after the settings refresh and measure the backing
        // against the chrome the keyboard surface itself uses.
        sut.cachedLiquidGlassMaterialEnabled = true
        KeyboardKeyStyler.seasonalContext = .disabled

        sut.presentQuickMenu()
        sut.view.layoutIfNeeded()

        let panel = try XCTUnwrap(findQuickMenuPanel(in: sut.view))
        XCTAssertTrue(
            panel.backingIsInstalled,
            "\(layout.rawValue): the quick-menu panel must install its surface backing")

        let traits = sut.traitCollection
        let fill = try XCTUnwrap(
            panel.installedBackingFillColor,
            "\(layout.rawValue): the installed backing must expose its fill colour")
        XCTAssertGreaterThan(
            fill.resolvedColor(with: traits).cgColor.alpha, 0,
            "\(layout.rawValue): the backing fill must not fall back to .clear — the seam shows through")
        assertColor(
            fill, equals: KeyboardKeyStyler.keyboardSurfaceMaterialTintColor, traits: traits,
            message: "\(layout.rawValue): the backing fill must equal the keyboard surface tint")
        XCTAssertEqual(
            panel.backgroundColor?.resolvedColor(with: traits).cgColor.alpha ?? 1, 0, accuracy: 0.001,
            "\(layout.rawValue): the panel itself stays transparent; the backing paints")

        sut.forceDismissQuickMenu()
        sut.view.layoutIfNeeded()
        XCTAssertNil(
            findQuickMenuPanel(in: sut.view),
            "\(layout.rawValue): dismiss must remove the backed panel")
        XCTAssertFalse(
            visibleKeyButtons(in: sut.rootStack).isEmpty,
            "\(layout.rawValue): covered key rows must come back after dismiss")
    }

    @MainActor
    func testLayoutSwitchFailsClosedWhenTheOwnerCannotConfirmSchema() throws {
        let suite = "uk.quickmenu.schema.unavailable.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(KeyboardLayoutStyle.nineKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        sut.cachedLayoutStyle = .nineKey
        let probe = QuickMenuOptionProbe()
        sut.controller.isResponsiveRimePipelineEnabled = true
        sut.controller.isThreadAffineRimeOwnerEnabled = false
        sut.controller.rimeEngine = probe
        sut.controller.rebuildResponsiveRimeCoordinatorIfNeeded()
        // Owner is installed, but the affine gate no longer matches it, so the
        // ordered command is unavailable. That must not count as schema success.
        sut.controller.isThreadAffineRimeOwnerEnabled = true
        sut.controller.quickMenuSessionCommandConsumer = RimeSessionCommandGateway(controller: sut.controller)

        sut.presentQuickMenu()
        sut.handleQuickMenuRowTap(.layoutToggle)

        XCTAssertTrue(probe.schemaSelections.isEmpty)
        XCTAssertEqual(
            defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            KeyboardLayoutStyle.nineKey.rawValue)
        XCTAssertEqual(sut.cachedLayoutStyle, .nineKey)
    }

    @MainActor
    func testLayoutSwitchAppliesWhenTheSessionIsDemonstrablyAbsent() throws {
        let suite = "uk.quickmenu.schema.absent.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(KeyboardLayoutStyle.nineKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        sut.cachedLayoutStyle = .nineKey
        sut.controller.isResponsiveRimePipelineEnabled = false
        sut.controller.isThreadAffineRimeOwnerEnabled = false
        sut.controller.rimeEngine = nil
        sut.controller.quickMenuSessionCommandConsumer = nil

        sut.presentQuickMenu()
        sut.handleQuickMenuRowTap(.layoutToggle)

        XCTAssertEqual(
            defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            KeyboardLayoutStyle.twentySixKey.rawValue)
        XCTAssertEqual(sut.cachedLayoutStyle, .twentySixKey)
    }

    @MainActor
    func testLayoutSwitchFailsClosedWhenGatewayIsMissingButEngineExists() throws {
        let suite = "uk.quickmenu.schema.nogateway.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(KeyboardLayoutStyle.nineKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        sut.cachedLayoutStyle = .nineKey
        let probe = QuickMenuOptionProbe()
        sut.controller.isResponsiveRimePipelineEnabled = false
        sut.controller.isThreadAffineRimeOwnerEnabled = false
        sut.controller.rimeEngine = probe
        sut.controller.quickMenuSessionCommandConsumer = nil

        sut.presentQuickMenu()
        sut.handleQuickMenuRowTap(.layoutToggle)

        XCTAssertTrue(probe.schemaSelections.isEmpty)
        XCTAssertEqual(
            defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            KeyboardLayoutStyle.nineKey.rawValue)
        XCTAssertEqual(sut.cachedLayoutStyle, .nineKey)
    }

    @MainActor
    func testQueuedSchemaFailureRollsBackTheLayoutPreference() throws {
        let suite = "uk.quickmenu.schema.queued.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(KeyboardLayoutStyle.nineKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        sut.cachedLayoutStyle = .nineKey
        let probe = QuickMenuOptionProbe()
        probe.acceptSchema = false
        sut.controller.isResponsiveRimePipelineEnabled = true
        sut.controller.isThreadAffineRimeOwnerEnabled = false
        sut.controller.rimeEngine = probe
        sut.controller.rebuildResponsiveRimeCoordinatorIfNeeded()
        let gateway = RimeSessionCommandGateway(controller: sut.controller)
        sut.controller.quickMenuSessionCommandConsumer = gateway
        // Real gate-on owner with work already queued, so schema selection is
        // scheduled instead of confirmed on the caller stack.
        sut.controller.responsiveRimeCoordinator?.scheduleProcessKey("n")

        sut.presentQuickMenu()
        sut.handleQuickMenuRowTap(.layoutToggle)
        sut.controller.responsiveRimeCoordinator?.flushPending()

        XCTAssertEqual(probe.schemaSelections, ["luna_pinyin"])
        XCTAssertEqual(
            defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            KeyboardLayoutStyle.nineKey.rawValue)
        XCTAssertEqual(sut.cachedLayoutStyle, .nineKey)
    }

    @MainActor
    func testGateOnSchemaSuccessStillAppliesTheLayout() throws {
        let suite = "uk.quickmenu.schema.gateon.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(KeyboardLayoutStyle.nineKey.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        sut.cachedLayoutStyle = .nineKey
        let probe = QuickMenuOptionProbe()
        sut.controller.isResponsiveRimePipelineEnabled = true
        sut.controller.isThreadAffineRimeOwnerEnabled = false
        sut.controller.rimeEngine = probe
        sut.controller.rebuildResponsiveRimeCoordinatorIfNeeded()
        sut.controller.quickMenuSessionCommandConsumer = RimeSessionCommandGateway(controller: sut.controller)

        sut.presentQuickMenu()
        sut.handleQuickMenuRowTap(.layoutToggle)

        XCTAssertEqual(probe.schemaSelections, ["luna_pinyin"])
        XCTAssertEqual(
            defaults.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            KeyboardLayoutStyle.twentySixKey.rawValue)
        XCTAssertEqual(sut.cachedLayoutStyle, .twentySixKey)
    }

    @MainActor
    func testSimplificationRollsBackSessionAndPreferenceAfterPartialWrite() throws {
        let suite = "uk.quickmenu.simplification.rollback.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "rime_simplification")
        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        let probe = QuickMenuOptionProbe()
        probe.runtimeSelection = RimeRuntimeSelection(
            baseSchemaID: "luna_pinyin", layoutStyle: .twentySixKey, t9ReadinessMatched: false)
        XCTAssertEqual(probe.setOption("zh_hans", value: false), .confirmed(false))
        probe.failingOptionNames = ["zh_hant"]
        sut.controller.isResponsiveRimePipelineEnabled = false
        sut.controller.isThreadAffineRimeOwnerEnabled = false
        sut.controller.rimeEngine = probe
        sut.controller.quickMenuSessionCommandConsumer = RimeSessionCommandGateway(controller: sut.controller)

        sut.presentQuickMenu()
        sut.handleQuickMenuRowTap(.simplification)

        XCTAssertEqual(probe.getOption("zh_hans"), .confirmed(false))
        XCTAssertEqual(probe.optionWrites["zh_hans"], false)
        XCTAssertNil(probe.optionWrites["zh_hant"])
        XCTAssertEqual(defaults.object(forKey: "rime_simplification") as? Bool, false)
        XCTAssertEqual(sut.quickMenuState, .menuOpening)
    }

    @MainActor
    func testDismissRestoresCoveredKeyRows() throws {
        let sut = try installedKeyboard()
        let before = visibleKeyButtons(in: sut.rootStack)
        XCTAssertFalse(before.isEmpty)
        sut.presentQuickMenu()
        XCTAssertTrue(visibleKeyButtons(in: sut.rootStack).isEmpty)
        sut.forceDismissQuickMenu()
        XCTAssertEqual(sut.quickMenuState, .idle)
        let after = visibleKeyButtons(in: sut.rootStack)
        XCTAssertFalse(after.isEmpty)
        XCTAssertFalse(sut.rootStack.isHidden)
        XCTAssertEqual(sut.rootStack.alpha, 1, accuracy: 0.001)
        XCTAssertTrue(sut.rootStack.isUserInteractionEnabled)
        XCTAssertTrue(after.allSatisfy { !$0.isHidden && $0.isUserInteractionEnabled })
    }

    @MainActor
    func testSimplificationToggleAppliesTheLiveOptionAndReflectsIt() throws {
        let suite = "uk.quickmenu.simplification.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults

        let probe = QuickMenuOptionProbe()
        probe.runtimeSelection = RimeRuntimeSelection(
            baseSchemaID: "luna_pinyin", layoutStyle: .twentySixKey, t9ReadinessMatched: false)
        sut.controller.isResponsiveRimePipelineEnabled = false
        sut.controller.isThreadAffineRimeOwnerEnabled = false
        sut.controller.rimeEngine = probe
        sut.controller.quickMenuSessionCommandConsumer = RimeSessionCommandGateway(controller: sut.controller)

        sut.presentQuickMenu()
        sut.handleQuickMenuRowTap(.simplification)

        XCTAssertEqual(probe.optionWrites["zh_hans"], true)
        XCTAssertEqual(probe.optionWrites["simplification"], true)
        XCTAssertEqual(probe.getOption("zh_hans"), .confirmed(true))
        XCTAssertEqual(defaults.bool(forKey: "rime_simplification"), true)
        XCTAssertEqual(sut.quickMenuState, .idle)

        sut.presentQuickMenu()
        let tile = try XCTUnwrap(find("quickMenu.row.simplification", in: sut.view))
        XCTAssertEqual(tile.accessibilityValue, "简体")
    }

    @MainActor
    func testSimplificationStaysFailClosedWhenTheGatewayIsMissing() throws {
        let suite = "uk.quickmenu.simplification.closed.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sut = try installedKeyboard()
        sut.sharedDefaults = defaults
        let probe = QuickMenuOptionProbe()
        probe.runtimeSelection = RimeRuntimeSelection(
            baseSchemaID: "rime_ice", layoutStyle: .twentySixKey, t9ReadinessMatched: false)
        sut.controller.rimeEngine = probe
        sut.controller.quickMenuSessionCommandConsumer = nil

        sut.presentQuickMenu()
        let tile = try XCTUnwrap(find("quickMenu.row.simplification", in: sut.view))
        let before = tile.accessibilityValue
        sut.handleQuickMenuRowTap(.simplification)

        XCTAssertTrue(probe.optionWrites.isEmpty)
        XCTAssertNil(defaults.object(forKey: "rime_simplification"))
        XCTAssertEqual(sut.quickMenuState, .menuOpening)
        XCTAssertEqual(tile.accessibilityValue, before)
        XCTAssertNotEqual(tile.accessibilityValue, "繁体")
    }

    @MainActor
    private func installedKeyboard() throws -> KeyboardViewController {
        let sut = KeyboardViewController()
        sut.loadViewIfNeeded()
        sut.view.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
        sut.keyboardRowHeightSource = { 45 }
        sut.keyboardHeightGeometrySource = { .init(screenHeight: 844, isLandscape: false) }
        sut.prepareKeyboardHeightForAppearance()
        sut.installPreferredKeyboardHeight()
        sut.installKeyboardUIIfNeeded()
        _ = try XCTUnwrap(sut.rootStack)
        return sut
    }

    @MainActor
    private func allKeyButtons(in root: UIView) -> [KeyboardKeyButton] {
        var found: [KeyboardKeyButton] = []
        if let key = root as? KeyboardKeyButton {
            found.append(key)
        }
        for subview in root.subviews {
            found.append(contentsOf: allKeyButtons(in: subview))
        }
        return found
    }

    @MainActor
    private func visibleKeyButtons(in root: UIView) -> [UIButton] {
        var found: [UIButton] = []
        if let key = root as? KeyboardKeyButton, !key.isHidden, key.alpha > 0.01 {
            found.append(key)
        }
        for subview in root.subviews where !subview.isHidden && subview.alpha > 0.01 {
            found.append(contentsOf: visibleKeyButtons(in: subview))
        }
        return found
    }

    @MainActor
    private func find(_ identifier: String, in root: UIView) -> UIView? {
        if root.accessibilityIdentifier == identifier { return root }
        for subview in root.subviews {
            if let found = find(identifier, in: subview) { return found }
        }
        return nil
    }

    @MainActor
    private func findQuickMenuPanel(in root: UIView) -> QuickMenuPanelView? {
        if let panel = root as? QuickMenuPanelView { return panel }
        for subview in root.subviews {
            if let found = findQuickMenuPanel(in: subview) { return found }
        }
        return nil
    }

    /// Compares two colours by resolved components: the styler hands out dynamic
    /// colours, and `UIColor` identity/equality does not survive two accesses.
    @MainActor
    private func assertColor(
        _ actual: UIColor,
        equals expected: UIColor,
        traits: UITraitCollection,
        message: String
    ) {
        let resolvedActual = actual.resolvedColor(with: traits)
        let resolvedExpected = expected.resolvedColor(with: traits)
        var actualRed: CGFloat = 0
        var actualGreen: CGFloat = 0
        var actualBlue: CGFloat = 0
        var actualAlpha: CGFloat = 0
        var expectedRed: CGFloat = 0
        var expectedGreen: CGFloat = 0
        var expectedBlue: CGFloat = 0
        var expectedAlpha: CGFloat = 0
        XCTAssertTrue(
            resolvedActual.getRed(
                &actualRed, green: &actualGreen, blue: &actualBlue, alpha: &actualAlpha),
            message)
        XCTAssertTrue(
            resolvedExpected.getRed(
                &expectedRed, green: &expectedGreen, blue: &expectedBlue, alpha: &expectedAlpha),
            message)
        XCTAssertEqual(actualRed, expectedRed, accuracy: 0.001, message)
        XCTAssertEqual(actualGreen, expectedGreen, accuracy: 0.001, message)
        XCTAssertEqual(actualBlue, expectedBlue, accuracy: 0.001, message)
        XCTAssertEqual(actualAlpha, expectedAlpha, accuracy: 0.001, message)
    }

    @MainActor
    private func coveredKeyRows(in sut: KeyboardViewController) -> [UIView] {
        sut.rootStack.arrangedSubviews.filter { row in
            if row === sut.t9PinyinPathBarView { return false }
            if let bar = sut.candidateBar, row === bar || bar.isDescendant(of: row) { return false }
            return true
        }
    }
}

@MainActor
private final class QuickMenuOptionProbe: RimeEngine {
    var runtimeSelection: RimeRuntimeSelection?
    var onRuntimeSelectionChanged: ((RimeRuntimeSelection) -> Void)?
    private(set) var optionWrites: [String: Bool] = [:]
    private(set) var schemaSelections: [String] = []
    var acceptSchema = true
    /// Option names whose next `setOption` fails without mutating session state.
    var failingOptionNames: Set<String> = []

    func setOption(_ name: String, value: Bool) -> RimeOptionResult {
        if failingOptionNames.contains(name) {
            return .bridgeError
        }
        optionWrites[name] = value
        return .confirmed(value)
    }

    func getOption(_ name: String) -> RimeOptionResult {
        .confirmed(optionWrites[name] ?? false)
    }

    func processKey(_ key: String) -> RimeOutput { RimeOutput() }
    func selectCandidate(at index: Int) -> RimeOutput { RimeOutput() }
    func selectCandidate(globalIndex index: Int) -> RimeOutput { RimeOutput() }
    func candidateWindow(from globalIndex: Int, limit: Int) -> RimeCandidateWindow {
        RimeCandidateWindow(candidates: [], startIndex: 0, nextIndex: 0, hasMoreCandidates: false)
    }
    func deleteBackward() -> RimeOutput { RimeOutput() }
    func replaceInput(_ input: String) -> RimeOutput { RimeOutput() }
    func selectSchema(_ schemaID: String) -> Bool {
        schemaSelections.append(schemaID)
        return acceptSchema
    }
    func resetSession() {}
    func recoverSession() {}
    func suspendForVisibilityChange() {}
    func resumeAfterVisibilityChange() {}
    func isComposing() -> Bool { false }
    func pageUp() -> RimeOutput { RimeOutput() }
    func pageDown() -> RimeOutput { RimeOutput() }
}
