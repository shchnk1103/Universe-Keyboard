import KeyboardCore
import UIKit
import XCTest

/// PB-016 PR-2: quick-menu presentation model and pure view behavior.
///
/// The panel view source is compiled into this target (project exception,
/// PR1 pattern), so these are real behavior tests over the pure row model,
/// the four-state machine, the entry-visibility resolver, the T/S
/// capability gate and the three-state rollback policy (r3 §2.1/§3.2/§4.2/§5.1).
nonisolated
    final class QuickMenuPanelViewTests: XCTestCase
{
    // MARK: - Row model (design r1 §3.2 minimal set: exactly four rows)

    func testPanelRowModelContainsExactlyFourRowsInFrozenOrder() {
        XCTAssertEqual(QuickMenuRow.allCases, [.layoutToggle, .simplification, .keyClick, .haptic])
    }

    @MainActor
    func testPanelViewBuildsAccessibilityElementsInRowOrder() {
        let panel = QuickMenuPanelView(models: QuickMenuPanelViewTests.makeModels())
        panel.layoutIfNeeded()

        let elements = panel.accessibilityElements?.compactMap { $0 as? UIView } ?? []
        XCTAssertEqual(
            elements.compactMap(\.accessibilityIdentifier),
            [
                "quickMenu.row.layoutToggle",
                "quickMenu.row.simplification",
                "quickMenu.row.keyClick",
                "quickMenu.row.haptic",
            ])
        XCTAssertFalse(
            elements.contains { $0.accessibilityIdentifier?.hasPrefix("quickMenu.geometrySlot") == true })
        XCTAssertFalse(panel.isAccessibilityElement, "the container itself must not steal focus")
    }

    @MainActor
    func testPanelSupportsVoiceOverEscapeAsDismissPath3() {
        let panel = QuickMenuPanelView(models: QuickMenuPanelViewTests.makeModels())
        var escapeCount = 0
        panel.onDismissRequest = { escapeCount += 1 }

        XCTAssertTrue(panel.accessibilityPerformEscape(), "escape must be consumed as a dismiss")
        XCTAssertEqual(escapeCount, 1, "escape must route to the controller dismiss path")
    }

    @MainActor
    func testDisabledRowIsNotTappableAndReadsAsDisabled() {
        var models = QuickMenuPanelViewTests.makeModels()
        models[1] = QuickMenuRowModel(
            row: .simplification, title: models[1].title, valueText: models[1].valueText, isEnabled: false)
        let panel = QuickMenuPanelView(models: models)
        panel.layoutIfNeeded()

        let rows = (panel.accessibilityElements?.compactMap { $0 as? UIControl } ?? []).filter {
            $0.accessibilityIdentifier?.hasPrefix("quickMenu.row.") == true
        }
        XCTAssertEqual(rows.count, 4, "panel must expose its four rows")
        XCTAssertFalse(rows[1].isEnabled, "capability-gated row must be disabled (ambiguity fail-closed)")
        XCTAssertEqual(
            rows[1].accessibilityValue, QuickMenuPanelView.unavailableIndication,
            "disabled row shows unavailable, not a fabricated setting")
        XCTAssertNotEqual(rows[1].accessibilityValue, "开")
        XCTAssertTrue(rows[1].accessibilityTraits.contains(.notEnabled))
    }

    // MARK: - Four-state machine (r3 §4.2 forceDismiss table)

    func testForceDismissOnIdleIsTheOnlyNoOp() {
        XCTAssertEqual(QuickMenuPresentationState.idle.forceDismissOutcome, .none)
    }

    func testForceDismissOnOpeningAndClosingIsSynchronousTeardown() {
        XCTAssertEqual(QuickMenuPresentationState.menuOpening.forceDismissOutcome, .teardownPanel)
        XCTAssertEqual(QuickMenuPresentationState.closing.forceDismissOutcome, .teardownPanel)
    }

    func testForceDismissOnLayoutSwitchingTearsPanelDownAndReleasesState() {
        XCTAssertEqual(QuickMenuPresentationState.layoutSwitching.forceDismissOutcome, .teardownPanel)
    }

    func testPanelPresentedOnlyInOpeningAndClosingStates() {
        XCTAssertFalse(QuickMenuPresentationState.idle.isPanelPresented)
        XCTAssertTrue(QuickMenuPresentationState.menuOpening.isPanelPresented)
        XCTAssertTrue(QuickMenuPresentationState.closing.isPanelPresented)
        XCTAssertFalse(QuickMenuPresentationState.layoutSwitching.isPanelPresented)
    }

    // MARK: - Entry visibility (r3 §4.1 pure recompute, S1 early-return branch)

    func testEntryVisibleInIdleWithoutMutexStates() {
        XCTAssertTrue(Self.entryVisible(state: .idle))
    }

    func testEntryStaysVisibleWhileMenuIsOpenForToggleDismiss() {
        XCTAssertTrue(Self.entryVisible(state: .menuOpening), "tap-UK-again is dismiss path #1")
    }

    func testEntryHiddenDuringClosingAndLayoutSwitching() {
        XCTAssertFalse(Self.entryVisible(state: .closing))
        XCTAssertFalse(Self.entryVisible(state: .layoutSwitching))
    }

    func testEntryHiddenUnderEveryMutexState() {
        XCTAssertTrue(Self.entryVisible(state: .idle))
        XCTAssertFalse(
            Self.entryVisible(state: .idle, isCandidateExpanded: true), "candidate panel is mutually exclusive")
        XCTAssertFalse(
            Self.entryVisible(state: .idle, isPinyinPathExpanded: true), "expanded path panel forbids the menu")
        XCTAssertFalse(
            Self.entryVisible(state: .idle, isNumberPadShortcutStripActive: true),
            "number-pad shortcut strip (early-return branch) must still hide the entry")
        XCTAssertFalse(
            Self.entryVisible(state: .idle, isRecoveryBlocked: true), "input recovery blocks the menu")
    }

    /// PB-016-UK-ENTRY-IDLE-AND-LOGO-FIX-001: the entry is idle-only. Any
    /// active preedit/composition or non-empty presented candidates hide it;
    /// clearing both restores it (the single hook re-runs on every fill).
    func testEntryHiddenWhileCompositionOrCandidatesActive() {
        XCTAssertFalse(
            Self.entryVisible(state: .idle, hasActiveComposition: true),
            "active preedit/composition must hide the entry")
        XCTAssertFalse(
            Self.entryVisible(state: .idle, hasPresentedCandidates: true),
            "non-empty presented candidates must hide the entry")
        XCTAssertFalse(
            Self.entryVisible(state: .menuOpening, hasPresentedCandidates: true),
            "even with the menu open, active candidates keep the entry down")
        XCTAssertTrue(
            Self.entryVisible(state: .idle),
            "a fully idle bar shows the entry again (automatic idle restore)")
        XCTAssertTrue(
            Self.entryVisible(state: .idle, hasActiveComposition: false, hasPresentedCandidates: false),
            "explicitly cleared composition and candidates restore the entry")
    }

    private static func entryVisible(
        state: QuickMenuPresentationState,
        isCandidateExpanded: Bool = false,
        isPinyinPathExpanded: Bool = false,
        isNumberPadShortcutStripActive: Bool = false,
        isRecoveryBlocked: Bool = false,
        hasActiveComposition: Bool = false,
        hasPresentedCandidates: Bool = false
    ) -> Bool {
        QuickMenuEntryVisibility.isVisible(
            quickMenuState: state,
            isCandidateExpanded: isCandidateExpanded,
            isPinyinPathExpanded: isPinyinPathExpanded,
            isNumberPadShortcutStripActive: isNumberPadShortcutStripActive,
            isRecoveryBlocked: isRecoveryBlocked,
            hasActiveComposition: hasActiveComposition,
            hasPresentedCandidates: hasPresentedCandidates
        )
    }

    // MARK: - T/S capability gate (r3 §2.1: ice/luna mapping, ambiguity disabled)

    func testSimplificationCapabilityForIceMapsTraditionalizationStates() {
        let capability = QuickMenuSimplificationCapability.resolve(schemaID: "rime_ice")
        XCTAssertEqual(capability?.optionName, "traditionalization")
        XCTAssertEqual(capability?.engineValueMeansTraditional, true, "ice: value true → 繁")
    }

    func testSimplificationCapabilityForLunaMapsSimplificationStates() {
        let capability = QuickMenuSimplificationCapability.resolve(schemaID: "luna_pinyin")
        XCTAssertEqual(capability?.optionName, "zh_hans")
        XCTAssertEqual(capability?.engineValueMeansTraditional, false, "luna: zh_hans true → 简")
        XCTAssertEqual(
            capability?.liveOptionAssignments(engineValue: true).map(\.name),
            ["zh_hans", "zh_hant", "zh_hant_hk", "zh_hant_tw", "simplification"])
        XCTAssertEqual(
            capability?.liveOptionAssignments(engineValue: true).map(\.value),
            [true, false, false, false, true])
    }

    func testSimplificationCapabilityNormalizesNineKeyBindingToIceFamily() {
        XCTAssertEqual(
            QuickMenuSimplificationCapability.resolve(schemaID: "t9")?.optionName, "traditionalization",
            "nine-key fog binding resolves to the rime_ice family without hardcoding at call sites")
    }

    func testSimplificationCapabilityIsDisabledForUnregisteredSchemas() {
        XCTAssertNil(QuickMenuSimplificationCapability.resolve(schemaID: "wanxiang"))
        // Empty schema IDs normalize to the builtin luna fallback (shared
        // `RimeSchemeCapabilityMatrix` semantics), never to a disabled row.
        XCTAssertEqual(
            QuickMenuSimplificationCapability.resolve(schemaID: "")?.optionName, "zh_hans")
        let ice = QuickMenuSimplificationCapability.resolve(schemaID: "rime_ice")
        XCTAssertEqual(
            ice?.liveOptionAssignments(engineValue: true).map(\.value),
            [true, false],
            "ice true is traditionalization on and the minimal-template simplification off")
    }

    // MARK: - Three-state rollback policy (r3 §5.1, R2)

    func testConfirmedValueCommitsAndAllowsPreferenceWriteBack() {
        let resolution = QuickMenuSimplificationResolution.resolve(
            outcome: .confirmed(true), previousEngineValue: false)
        XCTAssertEqual(resolution, .confirmed(engineValue: true))
        XCTAssertTrue(resolution.shouldWritePreferenceBack)
        XCTAssertFalse(resolution.shouldRollBackRowValue)
    }

    func testConfirmedFalseIsALegalTrueValueNotAFailure() {
        // 简 direction: `confirmed(false)` is the legitimate simplified result
        // (r3 §5.1 case 2), not a rollback.
        let resolution = QuickMenuSimplificationResolution.resolve(
            outcome: .confirmed(false), previousEngineValue: true)
        XCTAssertEqual(resolution, .confirmed(engineValue: false))
        XCTAssertTrue(resolution.shouldWritePreferenceBack)
        XCTAssertFalse(resolution.shouldRollBackRowValue)
    }

    func testSessionInvalidRollsBackWithoutPreferenceWriteBack() {
        let resolution = QuickMenuSimplificationResolution.resolve(
            outcome: .sessionInvalid, previousEngineValue: true)
        XCTAssertEqual(resolution, .rolledBack(previousEngineValue: true))
        XCTAssertFalse(resolution.shouldWritePreferenceBack, "failure must never write the preference back")
        XCTAssertTrue(resolution.shouldRollBackRowValue)
    }

    func testBridgeErrorRollsBackWithoutPreferenceWriteBack() {
        let resolution = QuickMenuSimplificationResolution.resolve(
            outcome: .bridgeError, previousEngineValue: false)
        XCTAssertEqual(resolution, .rolledBack(previousEngineValue: false))
        XCTAssertFalse(resolution.shouldWritePreferenceBack)
        XCTAssertTrue(resolution.shouldRollBackRowValue)
    }

    // MARK: Fixtures

    private static func makeModels() -> [QuickMenuRowModel] {
        QuickMenuRow.allCases.map { row in
            QuickMenuRowModel(row: row, title: row.title, valueText: "开", isEnabled: true)
        }
    }
}

// MARK: - REL-105-D3-UX-FIXES-001 fix 2: auto-close on success + copy rename

extension QuickMenuPanelViewTests {
    /// D3 device finding: the haptic row copy renames 触感反馈 → 按键震动
    /// (user-facing copy only; the `.haptic` case identifier stays).
    func testHapticRowTitleRenamesToKeyVibration() {
        XCTAssertEqual(QuickMenuRow.haptic.title, "按键震动")
        XCTAssertNotEqual(QuickMenuRow.haptic.title, "触感反馈")
    }

    /// D3 device finding: a successful toggle auto-closes the quick menu.
    /// A real `false` value stays a legal simplified result, not a failure.
    func testConfirmedSimplificationAutoClosesMenu() {
        XCTAssertTrue(
            QuickMenuSimplificationResolution.resolve(
                outcome: .confirmed(true), previousEngineValue: false
            ).shouldAutoDismissMenu)
        XCTAssertTrue(
            QuickMenuSimplificationResolution.resolve(
                outcome: .confirmed(false), previousEngineValue: true
            ).shouldAutoDismissMenu)
    }

    /// Failure/no-op does NOT close the menu: the user must see the error
    /// state (rolled-back row + announcement).
    func testRolledBackSimplificationKeepsMenuOpen() {
        XCTAssertFalse(
            QuickMenuSimplificationResolution.resolve(
                outcome: .sessionInvalid, previousEngineValue: true
            ).shouldAutoDismissMenu)
        XCTAssertFalse(
            QuickMenuSimplificationResolution.resolve(
                outcome: .bridgeError, previousEngineValue: false
            ).shouldAutoDismissMenu)
    }

    /// The local App Group toggle rows (按键音 / 按键震动) follow the same
    /// auto-close policy: applied closes, failure/no-op stays open.
    func testLocalToggleOutcomeAutoClosePolicy() {
        XCTAssertTrue(QuickMenuToggleOutcome.applied.shouldAutoDismissMenu)
        XCTAssertFalse(QuickMenuToggleOutcome.failedOrNoOp.shouldAutoDismissMenu)
    }
}

extension QuickMenuPanelViewTests {
    func testRowBuilderUsesConfirmedValuesAndFailClosedUnavailable() {
        let confirmed = QuickMenuRowModelBuilder.models(
            layoutStyle: .nineKey,
            canPersistLayoutChange: true,
            simplification: .confirmed(isTraditional: true),
            keyClick: .confirmed(isOn: true),
            haptic: .confirmed(isOn: false))
        XCTAssertEqual(confirmed.map(\.title), ["切换布局", "简繁切换", "按键音", "按键震动"])
        XCTAssertEqual(confirmed.map(\.valueText), ["九宫格", "繁体", "已开启", "已关闭"])
        XCTAssertEqual(confirmed.map(\.accessibilityHint), ["切换到全键盘", "切换到简体", "关闭按键音", "打开按键震动"])
        XCTAssertTrue(confirmed.allSatisfy(\.isEnabled))
        XCTAssertEqual(confirmed.map(\.isSelected), [true, true, true, false])

        let unavailable = QuickMenuRowModelBuilder.models(
            layoutStyle: .twentySixKey,
            canPersistLayoutChange: false,
            simplification: .unavailable,
            keyClick: .unavailable,
            haptic: .unavailable)
        XCTAssertTrue(unavailable.allSatisfy { !$0.isEnabled && $0.valueText == nil && $0.accessibilityHint == nil })
        XCTAssertEqual(
            QuickMenuRowModelBuilder.models(
                layoutStyle: .twentySixKey, canPersistLayoutChange: true,
                simplification: .confirmed(isTraditional: false),
                keyClick: .confirmed(isOn: false), haptic: .confirmed(isOn: true)
            ).map(\.valueText),
            ["全键盘", "简体", "已关闭", "已开启"])
    }

    @MainActor
    func testGridPinsFourEqualTilesAndEmptySecondRow() throws {
        let panel = try Self.host(
            QuickMenuPanelView(models: Self.confirmedModels()), size: CGSize(width: 390, height: 320))
        XCTAssertEqual(panel.layer.borderWidth, 0)
        XCTAssertFalse(panel.clipsToBounds)
        let tiles = try Self.rowTiles(in: panel)
        XCTAssertEqual(Set(tiles.map { $0.bounds.width }).count, 1)
        XCTAssertGreaterThanOrEqual(tiles[0].bounds.width, 44)
        XCTAssertGreaterThanOrEqual(tiles[0].bounds.height, 44)
        let first = tiles[0].convert(tiles[0].bounds, to: panel)
        XCTAssertEqual(first.minX, KeyboardDesignTokens.QuickMenu.outerMargin, accuracy: 1)
        for index in 1..<tiles.count {
            let previous = tiles[index - 1].convert(tiles[index - 1].bounds, to: panel)
            let current = tiles[index].convert(tiles[index].bounds, to: panel)
            XCTAssertEqual(current.minX - previous.maxX, KeyboardDesignTokens.QuickMenu.gridSpacing, accuracy: 1)
            XCTAssertEqual(current.height, previous.height, accuracy: 1)
        }
        XCTAssertEqual(tiles[0].layer.cornerRadius, 14)
        XCTAssertEqual(tiles[0].layer.cornerCurve, .continuous)
        let slots = (0..<4).map { Self.find("quickMenu.geometrySlot.\($0)", in: panel) }
        XCTAssertEqual(slots.compactMap { $0 }.count, 4)
        for slot in slots.compactMap({ $0 }) {
            XCTAssertFalse(slot is UIButton)
            XCTAssertFalse(slot.isAccessibilityElement)
            XCTAssertFalse(slot.isUserInteractionEnabled)
            XCTAssertNil(slot.accessibilityLabel)
        }
        XCTAssertNil(Self.find(KeyboardDesignTokens.QuickMenu.openSettingsIdentifier, in: panel))
        XCTAssertEqual(first.minY, KeyboardDesignTokens.QuickMenu.outerMargin, accuracy: 1)
        XCTAssertEqual(
            tiles.map { Self.stateText(in: $0) },
            ["九宫格", "繁体", "已开启", "已关闭"])
        XCTAssertNotNil(Self.symbolImage(in: tiles[0]))
    }

    @MainActor
    func testShortAndNarrowSurfacesScrollInsteadOfShrinkingHits() throws {
        let shortPanel = try Self.host(
            QuickMenuPanelView(models: Self.confirmedModels()), size: CGSize(width: 390, height: 100))
        let shortTiles = try Self.rowTiles(in: shortPanel)
        XCTAssertGreaterThanOrEqual(shortTiles[0].bounds.height, 44)
        let shortScroll = try XCTUnwrap(shortPanel.subviews.compactMap { $0 as? UIScrollView }.first)
        XCTAssertGreaterThan(shortScroll.contentSize.height, shortScroll.bounds.height + 1)

        let narrowPanel = try Self.host(
            QuickMenuPanelView(models: Self.confirmedModels()), size: CGSize(width: 180, height: 320))
        let narrowTiles = try Self.rowTiles(in: narrowPanel)
        XCTAssertGreaterThanOrEqual(narrowTiles[0].bounds.width, 44)
        let narrowScroll = try XCTUnwrap(narrowPanel.subviews.compactMap { $0 as? UIScrollView }.first)
        XCTAssertGreaterThanOrEqual(narrowScroll.contentSize.width, KeyboardDesignTokens.QuickMenu.minimumContentWidth)
        XCTAssertGreaterThan(narrowScroll.contentSize.width, narrowScroll.bounds.width + 1)
    }

    @MainActor
    func testUnoccupiedBackgroundDismissesWithoutCancellingTileHits() throws {
        let panel = QuickMenuPanelView(models: Self.confirmedModels())
        var dismissed = 0
        var selected: QuickMenuRow?
        panel.onDismissRequest = { dismissed += 1 }
        panel.onSelectRow = { selected = $0 }
        let tile = try XCTUnwrap(Self.rowTiles(in: try Self.host(panel, size: CGSize(width: 390, height: 320))).first)
        XCTAssertFalse(panel.shouldRouteUnoccupiedTap(from: tile))
        XCTAssertTrue(panel.shouldRouteUnoccupiedTap(from: panel))
        let slot = try XCTUnwrap(Self.find("quickMenu.geometrySlot.0", in: panel))
        XCTAssertTrue(panel.shouldRouteUnoccupiedTap(from: slot))
        let tap = try XCTUnwrap(panel.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first)
        XCTAssertFalse(tap.cancelsTouchesInView)
        panel.unoccupiedBackgroundTapped()
        XCTAssertEqual(dismissed, 1)
        // UIControl.sendActions needs a host UIApplication, which this bundle does not have.
        panel.rowTapped(tile)
        XCTAssertEqual(selected, .layoutToggle)
        XCTAssertEqual(dismissed, 1)
    }

    @MainActor
    func testManualInstructionStaysAccessibleWithoutClaimingSuccess() throws {
        let panel = try Self.host(
            QuickMenuPanelView(models: Self.confirmedModels()), size: CGSize(width: 390, height: 320))
        panel.setManualOpenInstruction(QuickMenuContainingAppLink.manualInstruction)
        let label = try XCTUnwrap(Self.find(KeyboardDesignTokens.QuickMenu.manualInstructionIdentifier, in: panel))
        XCTAssertEqual(label.accessibilityLabel, QuickMenuContainingAppLink.manualInstruction)
        XCTAssertFalse(QuickMenuContainingAppLink.manualInstruction.contains("已打开"))
        XCTAssertTrue(label.isAccessibilityElement)
        let ids = (panel.accessibilityElements ?? []).compactMap { ($0 as? UIView)?.accessibilityIdentifier }
        XCTAssertTrue(ids.contains(KeyboardDesignTokens.QuickMenu.manualInstructionIdentifier))
        XCTAssertTrue(try Self.rowTiles(in: panel)[0].isEnabled)
        panel.setManualOpenInstruction(nil)
        XCTAssertFalse(label.isAccessibilityElement)
    }

    @MainActor
    func testMissingSymbolFallsBackToAVisibleGlyph() throws {
        var models = Self.confirmedModels()
        models[0] = QuickMenuRowModel(
            row: .layoutToggle, title: "切换布局", valueText: "九宫格", isEnabled: true,
            symbolName: "not.a.real.symbol.kbquickmenu", isSelected: true)
        let panel = try Self.host(QuickMenuPanelView(models: models), size: CGSize(width: 390, height: 280))
        let tile = try Self.rowTiles(in: panel)[0]
        XCTAssertNotNil(Self.symbolImage(in: tile))
    }

    @MainActor
    func testOpenerFakeCoversAcceptedRejectedNilContextAndDuplicateTap() {
        let accepted = DeferredOpener()
        accepted.accepted = true
        let acceptedCoordinator = QuickMenuSettingsOpenCoordinator(opener: accepted)
        acceptedCoordinator.openSettings()
        XCTAssertEqual(accepted.calls, 1)
        XCTAssertNil(acceptedCoordinator.manualInstruction)
        XCTAssertFalse(QuickMenuContainingAppLink.manualInstruction.contains("已打开"))

        let rejected = DeferredOpener()
        rejected.accepted = false
        let rejectedCoordinator = QuickMenuSettingsOpenCoordinator(opener: rejected)
        rejectedCoordinator.openSettings()
        XCTAssertEqual(rejectedCoordinator.manualInstruction, QuickMenuContainingAppLink.manualInstruction)

        let deferred = DeferredOpener()
        deferred.completesImmediately = false
        let duplicate = QuickMenuSettingsOpenCoordinator(opener: deferred)
        duplicate.openSettings()
        duplicate.openSettings()
        XCTAssertEqual(deferred.calls, 1)
        deferred.finish(true)
        XCTAssertNil(duplicate.manualInstruction)
        duplicate.openSettings()
        XCTAssertEqual(deferred.calls, 2)

        let missing = QuickMenuResponderChainOpener()
        let missingCoordinator = QuickMenuSettingsOpenCoordinator(opener: missing)
        missingCoordinator.openSettings()
        XCTAssertEqual(missingCoordinator.manualInstruction, QuickMenuContainingAppLink.manualInstruction)
    }

    @MainActor
    func testResponderChainOpenerRoutesAcceptedRejectedAndMissingHost() {
        let acceptedHost = QuickMenuOpenHostSpy()
        acceptedHost.accepted = true
        let child = UIView()
        acceptedHost.addSubview(child)
        let opener = QuickMenuResponderChainOpener()
        opener.start = child
        var acceptedResult: Bool?
        opener.openSettings(QuickMenuContainingAppLink.settingsURL) { acceptedResult = $0 }
        XCTAssertEqual(acceptedHost.calls, 1)
        XCTAssertEqual(acceptedHost.lastURL, QuickMenuContainingAppLink.settingsURL)
        XCTAssertEqual(acceptedResult, true)

        let rejectedHost = QuickMenuOpenHostSpy()
        rejectedHost.accepted = false
        let rejectedChild = UIView()
        rejectedHost.addSubview(rejectedChild)
        opener.start = rejectedChild
        var rejectedResult: Bool?
        opener.openSettings(QuickMenuContainingAppLink.settingsURL) { rejectedResult = $0 }
        XCTAssertEqual(rejectedResult, false)

        let orphan = UIView()
        opener.start = orphan
        var missingResult: Bool?
        opener.openSettings(QuickMenuContainingAppLink.settingsURL) { missingResult = $0 }
        XCTAssertEqual(missingResult, false)
        XCTAssertEqual(rejectedHost.calls, 1)
    }

    private static func confirmedModels() -> [QuickMenuRowModel] {
        QuickMenuRowModelBuilder.models(
            layoutStyle: .nineKey, canPersistLayoutChange: true, simplification: .confirmed(isTraditional: true),
            keyClick: .confirmed(isOn: true), haptic: .confirmed(isOn: false))
    }

    @MainActor
    private static func host(_ panel: QuickMenuPanelView, size: CGSize) throws -> QuickMenuPanelView {
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        panel.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            panel.topAnchor.constraint(equalTo: host.view.topAnchor),
            panel.bottomAnchor.constraint(equalTo: host.view.bottomAnchor),
        ])
        host.view.layoutIfNeeded()
        return panel
    }

    @MainActor
    private static func rowTiles(in panel: UIView) throws -> [UIButton] {
        try [
            "quickMenu.row.layoutToggle", "quickMenu.row.simplification", "quickMenu.row.keyClick",
            "quickMenu.row.haptic",
        ]
        .map { try XCTUnwrap(find($0, in: panel) as? UIButton) }
    }

    @MainActor
    private static func find(_ identifier: String, in root: UIView) -> UIView? {
        if root.accessibilityIdentifier == identifier { return root }
        for subview in root.subviews {
            if let found = find(identifier, in: subview) { return found }
        }
        return nil
    }

    @MainActor
    private static func stateText(in tile: UIView) -> String? {
        tile.subviews.compactMap { $0 as? UILabel }.compactMap(\.text).dropFirst().first
            ?? nestedLabels(in: tile).compactMap(\.text).dropFirst().first
    }

    @MainActor
    private static func nestedLabels(in view: UIView) -> [UILabel] {
        view.subviews.flatMap { subview -> [UILabel] in
            (subview as? UILabel).map { [$0] } ?? nestedLabels(in: subview)
        }
    }

    @MainActor
    private static func symbolImage(in tile: UIView) -> UIImage? {
        if let image = (tile as? UIButton)?.image(for: .normal) { return image }
        for subview in tile.subviews {
            if let image = (subview as? UIImageView)?.image { return image }
            if let image = symbolImage(in: subview) { return image }
        }
        return nil
    }
}

extension QuickMenuPanelViewTests {
    @MainActor
    func testTileTypographyScalesAndScrollsAtAccessibilitySizes() throws {
        let panel = QuickMenuPanelView(models: Self.confirmedModels())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        panel.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            panel.topAnchor.constraint(equalTo: host.view.topAnchor),
            panel.bottomAnchor.constraint(equalTo: host.view.bottomAnchor),
        ])
        host.view.layoutIfNeeded()
        panel.updateTraitsIfNeeded()
        let tile = try Self.rowTiles(in: panel)[0]
        let labels = Self.nestedLabels(in: tile)
        let caption = try XCTUnwrap(labels.first)
        let state = try XCTUnwrap(labels.dropFirst().first)
        XCTAssertTrue(caption.adjustsFontForContentSizeCategory)
        XCTAssertTrue(state.adjustsFontForContentSizeCategory)
        XCTAssertFalse(caption.adjustsFontSizeToFitWidth)
        XCTAssertFalse(state.adjustsFontSizeToFitWidth)
        XCTAssertGreaterThan(caption.font.pointSize, 12)
        XCTAssertGreaterThan(state.font.pointSize, 11)
        let captionNeeded = caption.sizeThatFits(
            CGSize(width: max(caption.bounds.width, 1), height: .greatestFiniteMagnitude)
        ).height
        let stateNeeded = state.sizeThatFits(
            CGSize(width: max(state.bounds.width, 1), height: .greatestFiniteMagnitude)
        ).height
        XCTAssertGreaterThanOrEqual(caption.bounds.height + 1, captionNeeded)
        XCTAssertGreaterThanOrEqual(state.bounds.height + 1, stateNeeded)
        XCTAssertGreaterThanOrEqual(tile.bounds.height, 44)
        let scroll = try XCTUnwrap(panel.subviews.compactMap { $0 as? UIScrollView }.first)
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height + 1)
    }

    @MainActor
    func testMissingAppGroupAndUnavailableCapabilityShowAnExplicitIndication() throws {
        let missingGroup = QuickMenuRowModelBuilder.models(
            layoutStyle: .twentySixKey, canPersistLayoutChange: false, simplification: .unavailable,
            keyClick: .unavailable, haptic: .unavailable)
        let panel = try Self.host(
            QuickMenuPanelView(models: missingGroup), size: CGSize(width: 390, height: 320))
        for tile in try Self.rowTiles(in: panel) {
            XCTAssertFalse(tile.isEnabled)
            XCTAssertEqual(tile.accessibilityValue, QuickMenuPanelView.unavailableIndication)
            XCTAssertEqual(Self.stateText(in: tile), QuickMenuPanelView.unavailableIndication)
            XCTAssertNil(tile.accessibilityHint)
            let texts = Self.nestedLabels(in: tile).compactMap(\.text)
            XCTAssertFalse(texts.contains("全键盘"))
            XCTAssertFalse(texts.contains("已开启") || texts.contains("已关闭"))
            XCTAssertFalse(texts.contains("简体") || texts.contains("繁体"))
        }

        let capabilityOff = QuickMenuRowModelBuilder.models(
            layoutStyle: .nineKey, canPersistLayoutChange: true, simplification: .unavailable,
            keyClick: .confirmed(isOn: true), haptic: .confirmed(isOn: false))
        let mixed = try Self.host(
            QuickMenuPanelView(models: capabilityOff), size: CGSize(width: 390, height: 320))
        let tiles = try Self.rowTiles(in: mixed)
        XCTAssertEqual(tiles[1].accessibilityValue, QuickMenuPanelView.unavailableIndication)
        XCTAssertEqual(Self.stateText(in: tiles[0]), "九宫格")
        XCTAssertEqual(Self.stateText(in: tiles[2]), "已开启")
        XCTAssertNotEqual(tiles[1].accessibilityValue, "简体")
        XCTAssertNotEqual(tiles[1].accessibilityValue, "繁体")
    }
}

@MainActor
private final class QuickMenuOpenHostSpy: UIView {
    var accepted = false
    private(set) var calls = 0
    private(set) var lastURL: URL?

    @objc(openURL:options:completionHandler:)
    func openURL(_ url: URL, options: NSDictionary, completionHandler: @escaping (Bool) -> Void) {
        calls += 1
        lastURL = url
        completionHandler(accepted)
    }
}

@MainActor
private final class DeferredOpener: QuickMenuContainingAppOpening {
    var calls = 0
    var accepted = true
    var completesImmediately = true
    private var completion: (@MainActor (Bool) -> Void)?

    func openSettings(_ url: URL, completion: @escaping @MainActor (Bool) -> Void) {
        calls += 1
        XCTAssertEqual(url.scheme, "universekeyboard")
        XCTAssertEqual(url.host, "settings")
        if completesImmediately {
            completion(accepted)
        } else {
            self.completion = completion
        }
    }

    func finish(_ accepted: Bool) {
        completion?(accepted)
        completion = nil
    }
}
