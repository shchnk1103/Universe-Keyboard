import KeyboardCore
import KeyboardPreviewUI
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

/// Layer chrome snapshot for a covered `KeyboardKeyButton` under the open
/// quick menu. Shadow and border must be restored exactly on teardown so a
/// layout switch does not leave keys without styler defaults.
final class QuickMenuCoveredKeyLayerSnapshot {
    weak var view: UIView?
    let shadowOpacity: Float
    let borderWidth: CGFloat

    init(view: UIView, shadowOpacity: Float, borderWidth: CGFloat) {
        self.view = view
        self.shadowOpacity = shadowOpacity
        self.borderWidth = borderWidth
    }
}

/// Visibility snapshot for key rows covered by the open quick menu. Restoring
/// these fields is what keeps a layout switch from leaving an empty tray.
final class QuickMenuCoveredKeyRowSnapshot {
    weak var view: UIView?
    let isHidden: Bool
    let alpha: CGFloat
    let isUserInteractionEnabled: Bool
    let keyLayers: [QuickMenuCoveredKeyLayerSnapshot]

    init(
        view: UIView, isHidden: Bool, alpha: CGFloat, isUserInteractionEnabled: Bool,
        keyLayers: [QuickMenuCoveredKeyLayerSnapshot] = []
    ) {
        self.view = view
        self.isHidden = isHidden
        self.alpha = alpha
        self.isUserInteractionEnabled = isUserInteractionEnabled
        self.keyLayers = keyLayers
    }
}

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
    var coveredKeyRows: [QuickMenuCoveredKeyRowSnapshot] = []
    /// Last known engine simplification value (fallback when no synchronous
    /// engine read-back is available, e.g. thread-affine owner not ready).
    var simplificationEngineValue: Bool?
    /// Monotonic id for the layout-switch transaction. A schema result whose
    /// generation does not match is stale and must not roll the preference back.
    var layoutSwitchGeneration: UInt64 = 0
    var layoutSwitchPreviousRaw: String?
    var layoutSwitchPreviousT9Matched = false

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
        // Clear, in both Light and Dark, so the scrim cannot paint a second
        // tray color over keyboardSurfaceFillView / Liquid Glass.
        scrim.backgroundColor = .clear
        scrim.accessibilityElementsHidden = true
        view.addSubview(scrim)

        let panel = QuickMenuPanelView(models: quickMenuRowModels())
        panel.applySurfaceColor(.clear)
        // The panel itself stays clear; its backing paints the same material and
        // tint as the keyboard surface so the strip under the candidate bar is
        // not a seam (BUG-107).
        panel.applyBackingStyle(
            traits: traitCollection, liquidGlassEnabled: isExperimentalLiquidGlassMaterialEnabled)
        panel.onSelectRow = { [weak self] row in
            self?.handleQuickMenuRowTap(row)
        }
        panel.onDismissRequest = { [weak self] in
            // Dismiss paths #2 and #3: unoccupied background and VoiceOver escape.
            self?.forceDismissQuickMenu()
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
        // Hide the key rows the clear overlay covers so letters do not show
        // through the glass. The candidate bar and compact T9 path stay up.
        box.coveredKeyRows = hideQuickMenuCoveredKeyRows()
        // VoiceOver: covered rows hide while the compact T9 path bar stays
        // focusable and interactive outside the overlay (r3 §4.3).
        box.coveredAccessibilityViews = box.coveredKeyRows.compactMap { snapshot in
            guard let row = snapshot.view else { return nil }
            let previous = row.accessibilityElementsHidden
            row.accessibilityElementsHidden = true
            return (row, previous)
        }
        UIAccessibility.post(notification: .layoutChanged, argument: panel.preferredInitialAccessibilityElement)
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
        restoreQuickMenuCoveredKeyRows(box.coveredKeyRows)
        box.coveredKeyRows = []
        restoreCoveredAccessibility(box.coveredAccessibilityViews)
        box.coveredAccessibilityViews = []
        box.panel?.removeFromSuperview()
        box.panel = nil
        box.scrim?.removeFromSuperview()
        box.scrim = nil
        rootStack?.isHidden = false
        rootStack?.alpha = 1
        rootStack?.isUserInteractionEnabled = true
    }

    /// Key rows under the open menu. The candidate bar and the compact T9 path
    /// bar stay visible and interactive.
    ///
    /// Do not set `isHidden`. These rows are arranged in `rootStack`, and a
    /// hidden arranged subview drops out of the stack's layout, collapsing the
    /// surface (and the clear menu panel pinned to it) to the candidate bar.
    /// Alpha and hit-testing hide the keys without changing that height.
    /// Teardown restores both from the snapshot.
    private func hideQuickMenuCoveredKeyRows() -> [QuickMenuCoveredKeyRowSnapshot] {
        guard let rootStack else { return [] }
        let covered = rootStack.arrangedSubviews.filter { !isQuickMenuChromeRow($0) }
        return covered.map { row in
            let keyLayers = snapshotAndZeroCoveredKeyLayers(in: row)
            let snapshot = QuickMenuCoveredKeyRowSnapshot(
                view: row, isHidden: row.isHidden, alpha: row.alpha,
                isUserInteractionEnabled: row.isUserInteractionEnabled, keyLayers: keyLayers)
            row.alpha = 0
            row.isUserInteractionEnabled = false
            return snapshot
        }
    }

    private func restoreQuickMenuCoveredKeyRows(_ snapshots: [QuickMenuCoveredKeyRowSnapshot]) {
        for snapshot in snapshots {
            guard let view = snapshot.view else { continue }
            view.isHidden = snapshot.isHidden
            view.alpha = snapshot.alpha
            view.isUserInteractionEnabled = snapshot.isUserInteractionEnabled
            for keyLayer in snapshot.keyLayers {
                guard let keyView = keyLayer.view else { continue }
                keyView.layer.shadowOpacity = keyLayer.shadowOpacity
                keyView.layer.borderWidth = keyLayer.borderWidth
            }
        }
    }

    /// Walk covered row subtrees and clear key-button layer chrome that can
    /// paint a full-width dark band through the clear Liquid Glass scrim.
    private func snapshotAndZeroCoveredKeyLayers(in root: UIView) -> [QuickMenuCoveredKeyLayerSnapshot] {
        var snapshots: [QuickMenuCoveredKeyLayerSnapshot] = []
        func walk(_ view: UIView) {
            if view is KeyboardKeyButton {
                let borderWidth = view.layer.borderWidth
                snapshots.append(
                    QuickMenuCoveredKeyLayerSnapshot(
                        view: view, shadowOpacity: view.layer.shadowOpacity, borderWidth: borderWidth))
                view.layer.shadowOpacity = 0
                if borderWidth > 0 {
                    view.layer.borderWidth = 0
                }
            }
            for child in view.subviews {
                walk(child)
            }
        }
        walk(root)
        return snapshots
    }

    private func isQuickMenuChromeRow(_ view: UIView) -> Bool {
        if view === t9PinyinPathBarView { return true }
        if let bar = candidateBar, view === bar || bar.isDescendant(of: view) { return true }
        return false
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

    func handleQuickMenuRowTap(_ row: QuickMenuRow) {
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
        let previousRaw = cachedLayoutStyle.rawValue
        let target: KeyboardLayoutStyle = cachedLayoutStyle == .nineKey ? .twentySixKey : .nineKey
        let resolved = resolvedQuickMenuSelection(layoutRawValue: target.rawValue)

        // Persist first. refreshCachedSettings copies the engine's previous
        // realized surface back onto cachedLayoutStyle, so the target chrome is
        // pinned again after that refresh. Returning to idle before reload
        // matters: reloadKeyboard force-dismisses, and doing so while still
        // `.layoutSwitching` re-enters teardown and leaves the tray empty.
        sharedDefaults?.set(target.rawValue, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        teardownQuickMenuPanel()
        box.state = .idle
        updateExpandButtonAppearance()
        box.layoutSwitchGeneration &+= 1
        let generation = box.layoutSwitchGeneration
        box.layoutSwitchPreviousRaw = previousRaw
        box.layoutSwitchPreviousT9Matched = cachedT9ReadinessMatched

        switch requestLayoutSchema(resolved.effectiveSchemaID, generation: generation) {
        case .applied, .deferred:
            presentSwitchedLayout(resolved)
        case .failed:
            rollbackQuickMenuLayout(to: previousRaw, t9Matched: box.layoutSwitchPreviousT9Matched)
        }
    }

    /// Same resolver the settings refresh uses, for the layout raw value the
    /// menu just wrote. The schema id is what the live session must select.
    private func resolvedQuickMenuSelection(layoutRawValue: String) -> RimeRuntimeSelection {
        let defaults = sharedDefaults
        var sharedDataDir: String?
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Self.appGroupID
        ) {
            sharedDataDir = container.appendingPathComponent("Rime/shared", isDirectory: true).path
        }
        let snapshot = RimeRuntimeSelectionBridge.registeredSnapshot(
            defaults: defaults,
            sharedDataDir: sharedDataDir
        )
        return RimeRuntimeSelection.resolveRegistered(
            baseSchemaID: defaults?.string(forKey: "rime_active_schema"),
            layoutRawValue: layoutRawValue,
            readinessMarker: snapshot.fogMarker,
            onDiskFingerprint: snapshot.fogFingerprint,
            schemeBinding26: defaults?.string(forKey: KeyboardLayoutSettingsKey.schemeBinding26),
            schemeBinding9: defaults?.string(forKey: KeyboardLayoutSettingsKey.schemeBinding9),
            readinessBySchema: snapshot.readinessBySchema,
            installedFamilies: snapshot.installedFamilies
        )
    }

    private enum LayoutSchemaRequest {
        /// Engine accepted, or there is demonstrably no live session to select on.
        case applied
        /// Gate-on work was scheduled. Chrome updates now; the result may roll back.
        case deferred
        /// The active session rejected the schema, or an owner could not confirm it.
        case failed
    }

    /// True only when nothing installed can hold a session: no engine, no
    /// gate-on owner, and neither responsive gate is armed. An engine or owner
    /// that cannot confirm the schema is active or indeterminate, not absent.
    private func quickMenuSessionIsDemonstrablyAbsent() -> Bool {
        if controller.threadAffineRimeCoordinator != nil || controller.responsiveRimeCoordinator != nil {
            return false
        }
        if controller.isResponsiveRimePipelineEnabled || controller.isThreadAffineRimeOwnerEnabled {
            return false
        }
        return controller.rimeEngine == nil
    }

    private func requestLayoutSchema(_ schemaID: String, generation: UInt64) -> LayoutSchemaRequest {
        guard let gateway = controller.quickMenuSessionCommandConsumer as? RimeSessionCommandGateway else {
            // Missing gateway cannot prove a live owner selected the schema.
            return quickMenuSessionIsDemonstrablyAbsent() ? .applied : .failed
        }
        gateway.onLayoutSchemaResult = { [weak self] resultGeneration, succeeded in
            self?.applyQuickMenuLayoutSchemaResult(succeeded: succeeded, generation: resultGeneration)
        }
        switch gateway.reselectSchemaOrdered(requested: schemaID) {
        case .schema(true):
            return .applied
        case .schema(false):
            return .failed
        case .queued:
            gateway.enqueueLayoutSchemaWaiter(generation)
            return .deferred
        case .unavailable, .option:
            // Unavailable is not confirmation. Fail closed unless the session
            // is demonstrably absent and there is nothing live to desynchronize.
            return quickMenuSessionIsDemonstrablyAbsent() ? .applied : .failed
        }
    }

    /// Late schema result. A generation mismatch is a stale transaction.
    func applyQuickMenuLayoutSchemaResult(succeeded: Bool, generation: UInt64) {
        let box = QuickMenuStateBox.box(for: self)
        guard generation == box.layoutSwitchGeneration else { return }
        guard !succeeded, let previousRaw = box.layoutSwitchPreviousRaw else { return }
        rollbackQuickMenuLayout(to: previousRaw, t9Matched: box.layoutSwitchPreviousT9Matched)
    }

    private func presentSwitchedLayout(_ resolved: RimeRuntimeSelection) {
        refreshCachedSettings(source: "quickMenuLayoutSwitch")
        pinQuickMenuLayoutChrome(resolved)
        reloadKeyboard()
        reapplyStoredSimplificationPreference()
    }

    private func pinQuickMenuLayoutChrome(_ resolved: RimeRuntimeSelection) {
        cachedLayoutStyle = resolved.effectiveLayoutStyle
        cachedT9ReadinessMatched = resolved.t9ReadinessMatched
        controller.usesT9InputSemantics = resolved.usesT9InputSemantics
    }

    private func rollbackQuickMenuLayout(to previousRaw: String, t9Matched: Bool) {
        sharedDefaults?.set(previousRaw, forKey: KeyboardLayoutSettingsKey.layoutStyle)
        refreshCachedSettings(source: "quickMenuLayoutSwitchRollback")
        // refresh copies the engine's previous realized surface. The rolled-back
        // preference is the surface the user still has, so pin that raw value.
        if let restored = KeyboardLayoutStyle(rawValue: previousRaw) {
            cachedLayoutStyle = restored
            cachedT9ReadinessMatched = restored == .nineKey && t9Matched
            controller.usesT9InputSemantics = restored == .nineKey && t9Matched
        }
        reloadKeyboard()
        UIAccessibility.post(
            notification: .announcement, argument: NSLocalizedString("切换未生效", comment: "Keyboard UI copy"))
    }

    /// Re-apply an explicit simplification preference to the active session.
    /// Missing preference stays untouched so a new session does not invent a choice.
    @discardableResult
    func reapplyStoredSimplificationPreference() -> RimeOptionResult {
        guard sharedDefaults?.object(forKey: quickMenuRimeSimplificationPreferenceKey) != nil else {
            return .bridgeError
        }
        let simplified = sharedDefaults?.bool(forKey: quickMenuRimeSimplificationPreferenceKey) ?? true
        guard let capability = QuickMenuSimplificationCapability.resolve(schemaID: activeQuickMenuSchemaID())
        else { return .bridgeError }
        let engineValue = capability.engineValueMeansTraditional ? !simplified : simplified
        return dispatchSimplificationOption(
            capability: capability, value: engineValue, allowRecoveryRetry: true)
    }

    // MARK: - Simplification (PR1 gateway, r3 §5.1 three-state)

    private func activeQuickMenuSchemaID() -> String {
        // Thread-affine mode publishes the realized schema on the bridge.
        // `underlyingRimeEngine` is nil there, so reading only the concrete
        // engine impl always fell through to rime_ice and set the wrong option.
        if let schema = controller.rimeEngine?.runtimeSelection?.effectiveSchemaID, !schema.isEmpty {
            return schema
        }
        if let schema = controller.underlyingRimeEngine?.runtimeSelection?.effectiveSchemaID, !schema.isEmpty {
            return schema
        }
        return "rime_ice"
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

    /// Dispatches every live option the schema family honors. The primary
    /// option is first: a missing gateway or `.unavailable` returns
    /// `.bridgeError` before any companion write, so failure stays fail-closed.
    /// A queued command is not success — the ordered `setOption` result is.
    ///
    /// Companions are written after the primary. If a later assignment fails,
    /// already-confirmed options are written back to the values read before
    /// the transaction, so the session is not left partially mutated while
    /// the caller reports failure and skips the preference write.
    private func dispatchSimplificationOption(
        capability: QuickMenuSimplificationCapability,
        value: Bool,
        allowRecoveryRetry: Bool
    ) -> RimeOptionResult {
        var assignments = capability.liveOptionAssignments(engineValue: value)
        if let primaryIndex = assignments.firstIndex(where: { $0.name == capability.optionName }) {
            let primary = assignments.remove(at: primaryIndex)
            assignments.insert(primary, at: 0)
        }
        let priors = assignments.map { assignment in
            (name: assignment.name, value: readBackSimplificationValue(optionName: assignment.name))
        }
        var confirmed: [(name: String, value: Bool)] = []
        var primaryResult: RimeOptionResult = .bridgeError
        for (index, assignment) in assignments.enumerated() {
            let result = dispatchSingleSimplificationOption(
                name: assignment.name, value: assignment.value, allowRecoveryRetry: allowRecoveryRetry)
            guard result == .confirmed(assignment.value) else {
                rollbackConfirmedSimplificationWrites(confirmed, priors: priors)
                return .bridgeError
            }
            confirmed.append((name: assignment.name, value: assignment.value))
            if index == 0 {
                primaryResult = result
            }
        }
        return primaryResult
    }

    /// Compensating writes for a simplification transaction that failed after
    /// at least one confirmed assignment. Unknown priors are left untouched;
    /// the transaction still returns failure so the preference is not updated.
    private func rollbackConfirmedSimplificationWrites(
        _ confirmed: [(name: String, value: Bool)],
        priors: [(name: String, value: Bool?)]
    ) {
        for write in confirmed.reversed() {
            guard let prior = priors.first(where: { $0.name == write.name })?.value, prior != write.value
            else { continue }
            _ = dispatchSingleSimplificationOption(
                name: write.name, value: prior, allowRecoveryRetry: false)
        }
    }

    /// Apply once on the active owner and use its result to confirm the change.
    private func dispatchSingleSimplificationOption(
        name: String,
        value: Bool,
        allowRecoveryRetry: Bool
    ) -> RimeOptionResult {
        guard let gateway = controller.quickMenuSessionCommandConsumer as? RimeSessionCommandGateway
        else { return .bridgeError }
        switch gateway.setOptionOrdered(name: name, value: value) {
        case .option(let result):
            if case .sessionInvalid = result, allowRecoveryRetry {
                if controller.isThreadAffineRimeOwnerEnabled {
                    _ = controller.threadAffineRimeCoordinator?.performOrderedNow(
                        .recoverSession, actionIDPrefix: "command-option")
                } else if controller.isResponsiveRimePipelineEnabled {
                    _ = controller.responsiveRimeCoordinator?.performOrderedNow(
                        .recoverSession, actionIDPrefix: "command-option")
                } else {
                    controller.underlyingRimeEngine?.recoverSession()
                }
                return dispatchSingleSimplificationOption(
                    name: name, value: value, allowRecoveryRetry: false)
            }
            return result
        case .queued, .unavailable, .schema:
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
            UIAccessibility.post(
                notification: .announcement, argument: NSLocalizedString("切换未生效", comment: "Keyboard UI copy"))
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
