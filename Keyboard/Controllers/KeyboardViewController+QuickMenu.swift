import KeyboardCore
import RimeBridge
import UIKit
import os

// MARK: - PB-016 PR-2: quick menu controller wiring
//
// Owns the mutable four-state presentation machine (r3 §3.2/§4.2), the six
// dismiss paths, the entry-visibility hook implementation (r3 §4.1) and the
// four row actions. The layout row rides the existing realized-selection
// pipeline (local preference → refreshCachedSettings → applyRealized… →
// reloadKeyboard); the T/S row rides PR1's RimeSessionCommandGateway with the
// three-state rollback (r3 §5.1). PR1 pipeline/bridge files are untouched.

/// MainActor state box for the quick menu. Swift extensions cannot declare
/// stored properties on `KeyboardViewController`, and the frozen ≤8-file
/// boundary excludes the main class file, so the box rides an associated
/// object; every access is MainActor-confined.
@MainActor
final class QuickMenuStateBox {
    var state: QuickMenuPresentationState = .idle
    var panel: QuickMenuPanelView?
    var scrim: UIView?
    var coveredAccessibilityViews: [(UIView, Bool)] = []
    /// Last known engine simplification value (fallback when no synchronous
    /// engine read-back is available, e.g. thread-affine owner not ready).
    var simplificationEngineValue: Bool?
    var settingsOpenCoordinator = QuickMenuSettingsOpenCoordinator(opener: QuickMenuExtensionContextOpener())

    private static nonisolated(unsafe) var storageKey: UInt8 = 0

    static func box(for owner: KeyboardViewController) -> QuickMenuStateBox {
        if let existing = objc_getAssociatedObject(owner, &storageKey) as? QuickMenuStateBox {
            return existing
        }
        let box = QuickMenuStateBox()
        objc_setAssociatedObject(owner, &storageKey, box, .OBJC_ASSOCIATION_RETAIN)
        return box
    }
}

/// Shared App Group key mirrored from the main App's `RimeSettingsStore`
/// (rime_simplification: `true` = 简体 output at next deploy).
private let quickMenuRimeSimplificationPreferenceKey = "rime_simplification"

extension KeyboardViewController {
    var quickMenuState: QuickMenuPresentationState {
        QuickMenuStateBox.box(for: self).state
    }

    // MARK: - Entry visibility hook (r3 §4.1: pure recompute, single hook)

    /// Called only from `refreshPasteToolbar(on:)` entry, from the cleanup /
    /// reload direct calls, and from the menu completion paths themselves.
    func refreshQuickMenuEntryVisibility(on targetBar: CandidateBarView? = nil) {
        let bar = targetBar ?? candidateBar as? CandidateBarView
        // Dismiss path #4: composition (or pending symbol) changes collapse the
        // menu non-manually; the menu only lives in an idle-composition state.
        if quickMenuState != .idle, isQuickMenuCompositionActive {
            forceDismissQuickMenu()
        }
        let visible = QuickMenuEntryVisibility.isVisible(
            quickMenuState: quickMenuState,
            isCandidateExpanded: isCandidateExpanded,
            isPinyinPathExpanded: isPinyinPathExpanded,
            isNumberPadShortcutStripActive: isT9NumberPadShortcutStripActive,
            isRecoveryBlocked: shouldBlockT9RecoveryPresentation,
            // PB-016-UK-ENTRY-IDLE-AND-LOGO-FIX-001: idle-only entry. Both
            // gates fail closed while preedit/composition or presented
            // candidates occupy the bar; the hook re-runs through the
            // `refreshPasteToolbar` defer on every candidate fill, so clearing
            // input restores the entry without a second visibility call.
            hasActiveComposition: isQuickMenuCompositionActive,
            hasPresentedCandidates: !presentedCandidates.isEmpty
        )
        bar?.setUkQuickMenuVisible(visible)
    }

    private var isQuickMenuCompositionActive: Bool {
        let state = controller.state
        return !state.currentComposition.isEmpty || state.insertedPreeditCount > 0
            || state.pendingPunctuation != nil || state.pendingKaomoji != nil
    }

    // MARK: - Present / dismiss

    func toggleQuickMenu() {
        if quickMenuState == .idle {
            presentQuickMenu()
        } else {
            // Dismiss path #1: tapping the entry again while the menu is open.
            forceDismissQuickMenu()
        }
    }

    func presentQuickMenu() {
        guard quickMenuState == .idle else { return }
        // Door guards (r2 §1): no menu over the expanded panels or recovery.
        guard !isCandidateExpanded, !isPinyinPathExpanded, !shouldBlockT9RecoveryPresentation,
            let surface = keyboardSurfaceView, let bar = candidateBar as? CandidateBarView
        else { return }

        let box = QuickMenuStateBox.box(for: self)
        box.state = .menuOpening

        let scrim = UIView()
        scrim.translatesAutoresizingMaskIntoConstraints = false
        scrim.backgroundColor = keyboardBackgroundColor
        scrim.accessibilityElementsHidden = true
        view.addSubview(scrim)

        let panel = QuickMenuPanelView(models: quickMenuRowModels())
        panel.applySurfaceColor(keyboardBackgroundColor)
        panel.onSelectRow = { [weak self] row in
            self?.handleQuickMenuRowTap(row)
        }
        panel.onDismissRequest = { [weak self] in
            // Dismiss paths #2 and #3: unoccupied background and VoiceOver escape.
            self?.forceDismissQuickMenu()
        }
        panel.onOpenAppSettings = { [weak self] in
            self?.openQuickMenuAppSettings()
        }
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)

        NSLayoutConstraint.activate([
            scrim.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            scrim.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scrim.bottomAnchor.constraint(equalTo: surface.bottomAnchor),

            panel.leadingAnchor.constraint(equalTo: scrim.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: scrim.trailingAnchor),
            panel.topAnchor.constraint(equalTo: scrim.topAnchor),
            panel.bottomAnchor.constraint(equalTo: scrim.bottomAnchor),
        ])

        box.scrim = scrim
        box.panel = panel
        updateExpandButtonAppearance()
        // VoiceOver: covered rows hide while the compact T9 path bar stays
        // focusable and interactive outside the overlay (r3 §4.3).
        box.coveredAccessibilityViews = hideCoveredAccessibility(in: rootStack, keeping: t9PinyinPathBarView)
        UIAccessibility.post(notification: .layoutChanged, argument: panel.preferredInitialAccessibilityElement)
    }

    private func openQuickMenuAppSettings() {
        let box = QuickMenuStateBox.box(for: self)
        if let contextOpener = box.settingsOpenCoordinator.opener as? QuickMenuExtensionContextOpener {
            contextOpener.extensionContext = extensionContext
        }
        let panel = box.panel
        box.settingsOpenCoordinator.openSettings { [weak panel] accepted in
            let instruction = accepted ? nil : QuickMenuContainingAppLink.manualInstruction
            panel?.setManualOpenInstruction(instruction)
        }
    }

    /// r3 §4.2 forceDismiss table. Idempotent: `.idle` with a completed
    /// teardown is the only no-op; every other state tears the panel down
    /// synchronously and releases to idle (the in-flight layout transaction
    /// releases through its own §3.2 paths, never revived here).
    func forceDismissQuickMenu() {
        let box = QuickMenuStateBox.box(for: self)
        switch box.state {
        case .idle:
            return
        case .menuOpening, .closing, .layoutSwitching:
            teardownQuickMenuPanel()
            box.state = .idle
            updateExpandButtonAppearance()
            refreshQuickMenuEntryVisibility()
            restoreQuickMenuEntryFocus()
        }
    }

    /// Synchronous teardown shared by every dismiss path (r3 §4.2): skips any
    /// remaining animation, removes the panel, restores mask and accessibility
    /// exactly once.
    private func teardownQuickMenuPanel() {
        let box = QuickMenuStateBox.box(for: self)
        restoreCoveredAccessibility(box.coveredAccessibilityViews)
        box.coveredAccessibilityViews = []
        box.panel?.removeFromSuperview()
        box.panel = nil
        box.scrim?.removeFromSuperview()
        box.scrim = nil
    }

    // MARK: - VoiceOver coverage (r3 §4.3, +ExpandedCandidatePanel precedent)

    private func restoreQuickMenuEntryFocus() {
        guard UIAccessibility.isVoiceOverRunning, let bar = candidateBar as? CandidateBarView else { return }
        if !bar.ukQuickMenuEntryButton.isHidden {
            UIAccessibility.post(notification: .layoutChanged, argument: bar.ukQuickMenuEntryButton)
        } else if !bar.expandButton.isHidden {
            UIAccessibility.post(notification: .layoutChanged, argument: bar.expandButton)
        }
    }

    // MARK: - Rows

    private func handleQuickMenuRowTap(_ row: QuickMenuRow) {
        switch row {
        case .layoutToggle:
            beginQuickMenuLayoutSwitch()
        case .simplification:
            toggleQuickMenuSimplification()
        case .keyClick:
            toggleQuickMenuFeedbackSwitch(KeyboardFeedbackSettingsKey.keyClickEnabled) { cached in
                cached.cachedKeyClickEnabled
            }
        case .haptic:
            toggleQuickMenuFeedbackSwitch(KeyboardFeedbackSettingsKey.hapticEnabled) { cached in
                cached.cachedHapticEnabled
            }
        }
    }

    /// Local App Group switches (key click / haptic). Write → snapshot → the
    /// snapshot path refreshes chrome through the single visibility hook.
    /// REL-105-D3: a write that actually lands (shared container present)
    /// auto-closes the menu; a missing container is a no-op and the menu stays
    /// open so the user sees the switch did not take effect.
    private func toggleQuickMenuFeedbackSwitch(
        _ key: String,
        readCurrent: (KeyboardViewController) -> Bool
    ) {
        let next = !readCurrent(self)
        let outcome: QuickMenuToggleOutcome
        if let defaults = sharedDefaults {
            defaults.set(next, forKey: key)
            outcome = .applied
        } else {
            outcome = .failedOrNoOp
        }
        refreshCachedSettings(source: "quickMenuFeedbackSwitch")
        redrawQuickMenuPanel()
        if outcome.shouldAutoDismissMenu {
            forceDismissQuickMenu()
        }
    }

    private func redrawQuickMenuPanel() {
        QuickMenuStateBox.box(for: self).panel?.update(models: quickMenuRowModels())
    }

    private func quickMenuRowModels() -> [QuickMenuRowModel] {
        let capability = QuickMenuSimplificationCapability.resolve(schemaID: activeQuickMenuSchemaID())
        let engineValue = currentSimplificationEngineValue(capability: capability)
        let simplification: QuickMenuSimplificationDisplayState
        if let capability, let engineValue {
            simplification = .confirmed(isTraditional: capability.engineValueMeansTraditional(engineValue))
        } else {
            simplification = .unavailable
        }
        let canPersist = sharedDefaults != nil
        let keyClick: QuickMenuLocalToggleState =
            canPersist ? .confirmed(isOn: cachedKeyClickEnabled) : .unavailable
        let haptic: QuickMenuLocalToggleState =
            canPersist ? .confirmed(isOn: cachedHapticEnabled) : .unavailable
        return QuickMenuRowModelBuilder.models(
            layoutStyle: cachedLayoutStyle,
            canPersistLayoutChange: canPersist,
            simplification: simplification,
            keyClick: keyClick,
            haptic: haptic)
    }

    // MARK: - Layout switch (existing realized-selection pipeline)

    private func beginQuickMenuLayoutSwitch() {
        let box = QuickMenuStateBox.box(for: self)
        guard box.state == .menuOpening else { return }
        let target: KeyboardLayoutStyle = cachedLayoutStyle == .nineKey ? .twentySixKey : .nineKey

        box.state = .layoutSwitching
        // layoutSwitching tears only the panel down; the switch transaction
        // releases through the §3.2 paths (reloadKeyboard / cleanup).
        teardownQuickMenuPanel()
        sharedDefaults?.set(target.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        // Existing chain: snapshot → resolveRegistered → applyRealized… →
        // reloadKeyboard (which force-dismisses and releases the state).
        refreshCachedSettings(source: "quickMenuLayoutSwitch")
        box.state = .idle
        updateExpandButtonAppearance()
    }

    // MARK: - Simplification (PR1 gateway, r3 §5.1 three-state)

    private func activeQuickMenuSchemaID() -> String {
        let engine = controller.underlyingRimeEngine as? RimeEngineImpl
        return engine?.runtimeSelection?.effectiveSchemaID ?? "rime_ice"
    }

    /// Synchronous engine read-back when an owner can answer without leaving
    /// the MainActor contract; `nil` falls back to the last tracked value.
    private func readBackSimplificationValue(optionName: String) -> Bool? {
        if !controller.isResponsiveRimePipelineEnabled {
            guard case .confirmed(let value) = controller.underlyingRimeEngine?.getOption(optionName)
            else { return nil }
            return value
        }
        guard let snapshot = readBackSimplificationSnapshot(optionName: optionName),
            case .confirmed(let value) = snapshot.optionResult
        else { return nil }
        return value
    }

    private func currentSimplificationEngineValue(capability: QuickMenuSimplificationCapability?) -> Bool? {
        guard let capability else { return nil }
        if let value = readBackSimplificationValue(optionName: capability.optionName) {
            QuickMenuStateBox.box(for: self).simplificationEngineValue = value
            return value
        }
        return QuickMenuStateBox.box(for: self).simplificationEngineValue
    }

    private func toggleQuickMenuSimplification() {
        guard let capability = QuickMenuSimplificationCapability.resolve(schemaID: activeQuickMenuSchemaID())
        else { return }
        let previous = currentSimplificationEngineValue(capability: capability) ?? false
        let target = !previous

        let outcome = dispatchSimplificationOption(
            capability: capability, value: target, allowRecoveryRetry: true)
        applySimplificationOutcome(outcome, capability: capability, previousEngineValue: previous)
    }

    /// Dispatches the option write through the PR1 gateway. Fail-closed answers
    /// synchronously; a gate-on queue is confirmed by an ordered get read-back
    /// (r3 §5.1: the read-back value is authoritative).
    private func dispatchSimplificationOption(
        capability: QuickMenuSimplificationCapability,
        value: Bool,
        allowRecoveryRetry: Bool
    ) -> RimeOptionResult {
        guard let gateway = controller.quickMenuSessionCommandConsumer as? RimeSessionCommandGateway
        else { return .bridgeError }
        switch gateway.setOption(name: capability.optionName, value: value) {
        case .option(let result):
            if case .sessionInvalid = result, allowRecoveryRetry {
                // r3 §5.1: one recoverSession retry, never a loop.
                controller.underlyingRimeEngine?.recoverSession()
                return dispatchSimplificationOption(
                    capability: capability, value: value, allowRecoveryRetry: false)
            }
            return result
        case .queued:
            guard let snapshot = readBackSimplificationSnapshot(optionName: capability.optionName),
                let optionResult = snapshot.optionResult
            else { return .bridgeError }
            if case .sessionInvalid = optionResult, allowRecoveryRetry {
                controller.responsiveRimeCoordinator?.performOrderedNow(
                    .recoverSession, actionIDPrefix: "command-option")
                return dispatchSimplificationOption(
                    capability: capability, value: value, allowRecoveryRetry: false)
            }
            return optionResult
        case .unavailable, .schema:
            return .bridgeError
        }
    }

    private func readBackSimplificationSnapshot(optionName: String) -> ResponsiveRimeSnapshot? {
        // The two owners are distinct classes, so the dispatch is split per
        // branch (the TypoCorrection sidecar-route precedent) instead of a
        // ternary, which has no common type.
        if controller.isThreadAffineRimeOwnerEnabled {
            return controller.threadAffineRimeCoordinator?.performOrderedNow(
                .getOption(optionName), actionIDPrefix: "command-option")
        }
        return controller.responsiveRimeCoordinator?.performOrderedNow(
            .getOption(optionName), actionIDPrefix: "command-option")
    }

    /// Three-state landing (r3 §5.1). Confirmed commits and writes the shared
    /// preference back so the next deploy keeps the choice; a real `false`
    /// value is the legitimate simplified result, not a failure. Failure rolls
    /// the row back, announces, and never writes the preference.
    func applySimplificationOutcome(
        _ outcome: RimeOptionResult,
        capability: QuickMenuSimplificationCapability,
        previousEngineValue: Bool
    ) {
        let resolution = QuickMenuSimplificationTransaction.resolve(
            outcome: outcome, previousEngineValue: previousEngineValue)
        let box = QuickMenuStateBox.box(for: self)
        switch resolution {
        case .confirmed(let engineValue):
            box.simplificationEngineValue = engineValue
            if resolution.shouldWritePreferenceBack {
                let traditional = capability.engineValueMeansTraditional(engineValue)
                sharedDefaults?.set(!traditional, forKey: quickMenuRimeSimplificationPreferenceKey)
            }
            replayQuickMenuCompositionIfFailClosed(outcome: outcome)
        case .rolledBack:
            box.simplificationEngineValue = previousEngineValue
            UIAccessibility.post(notification: .announcement, argument: "切换未生效")
        }
        redrawQuickMenuPanel()
        // REL-105-D3: a successful T/S switch closes the menu; a rollback keeps
        // it open so the user sees the error state (row value + announcement).
        if resolution.shouldAutoDismissMenu {
            forceDismissQuickMenu()
        }
    }

    /// Gate-on owners replay the live composition inside `setOption` handling
    /// (PR1); the fail-closed direct-held engine needs the explicit replay.
    private func replayQuickMenuCompositionIfFailClosed(outcome: RimeOptionResult) {
        guard case .confirmed = outcome, !controller.isResponsiveRimePipelineEnabled else { return }
        let effects = controller.replayCompositionAfterQuickMenuOptionChange()
        if !effects.isEmpty {
            syncUI(with: effects)
        }
    }
}

// MARK: - Three-state policy namespace
//
// `QuickMenuSimplificationTransaction` keeps the controller-side call site
// speaking the frozen contract vocabulary (resolve → confirmed / rolledBack);
// the pure implementation is `QuickMenuSimplificationResolution` in
// QuickMenuPanelView.swift, where it is unit-tested against the r3 §5.1 table.
enum QuickMenuSimplificationTransaction {
    static func resolve(
        outcome: RimeOptionResult,
        previousEngineValue: Bool
    ) -> QuickMenuSimplificationResolution {
        QuickMenuSimplificationResolution.resolve(
            outcome: outcome, previousEngineValue: previousEngineValue)
    }
}
