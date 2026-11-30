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
        XCTAssertEqual(elements.count, 4, "each menu row is one VoiceOver element, in row order")
        XCTAssertEqual(
            elements.compactMap(\.accessibilityIdentifier),
            [
                "quickMenu.row.layoutToggle",
                "quickMenu.row.simplification",
                "quickMenu.row.keyClick",
                "quickMenu.row.haptic",
            ])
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

        guard case let rows = panel.accessibilityElements?.compactMap({ $0 as? UIControl }) ?? [],
            rows.count == 4
        else { return XCTFail("panel must expose its four rows") }
        XCTAssertFalse(rows[1].isEnabled, "capability-gated row must be disabled (ambiguity fail-closed)")
        XCTAssertEqual(rows[1].accessibilityValue, nil, "disabled row reads no state value")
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
        XCTAssertEqual(capability?.optionName, "simplification")
        XCTAssertEqual(capability?.engineValueMeansTraditional, false, "luna: value true → 简")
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
            QuickMenuSimplificationCapability.resolve(schemaID: "")?.optionName, "simplification")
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
