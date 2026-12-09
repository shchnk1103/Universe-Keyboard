import KeyboardPreviewUI
import XCTest

/// PB-016 PR-2: UI wiring contracts for the quick menu. Keyboard.appex is not
/// linkable from XCTest, so these are source-contract checks over the
/// Extension sources (PR1 `QuickMenuSessionReleaseContractTests` pattern).
/// Every missing declaration fails the test: the contract demands the code.
final class QuickMenuUIContractTests: XCTestCase {
    private func sourceFile(_ relativePath: String) throws -> String {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let projectRoot = testsDirectory.deletingLastPathComponent()
        return try String(
            contentsOf: projectRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }

    /// Extracts a function body by brace matching. A missing declaration
    /// yields an empty body so the enclosing assertions fail (red), never skip.
    private func rangeOfFunction(_ declaration: String, in source: String) -> Range<String.Index> {
        guard let start = source.range(of: declaration)?.lowerBound,
            let openBrace = source[start...].firstIndex(of: "{")
        else { return source.startIndex..<source.startIndex }
        var depth = 0
        var index = openBrace
        while index < source.endIndex {
            let character = source[index]
            if character == "{" { depth += 1 }
            if character == "}" {
                depth -= 1
                if depth == 0 { return start..<source.index(after: index) }
            }
            index = source.index(after: index)
        }
        return source.startIndex..<source.startIndex
    }

    private func body(ofFunction declaration: String, in source: String) throws -> String {
        let range = rangeOfFunction(declaration, in: source)
        if range.isEmpty, source.contains(declaration) == false {
            throw XCTUnwrapFailure("missing declaration: \(declaration)")
        }
        return String(source[range])
    }

    private func body(ofFunction declaration: String, file: String) throws -> String {
        try body(ofFunction: declaration, in: sourceFile(file))
    }

    private func XCTUnwrapFailure(_ message: String) -> NSError {
        NSError(domain: "QuickMenuUIContractTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // MARK: - Single visibility hook (design r1 §3.1, r3 §4.1 rule 1)

    /// The hook sits at `refreshPasteToolbar(on:)` entry: after the controller
    /// guard, BEFORE the number-pad shortcut strip early return, so that the
    /// early-return branch still refreshes entry visibility (r3 S1 增补).
    /// Re-pinned by arch r4: hook function measured at
    /// `KeyboardViewController+CandidateBar.swift:375` on `d2bfe17`.
    func testVisibilityHookIsSingleAndSitsBeforeShortcutStripEarlyReturn() throws {
        let source = try sourceFile("Keyboard/Controllers/KeyboardViewController+CandidateBar.swift")
        let hookBody = try body(
            ofFunction: "func refreshPasteToolbar(on newBar: CandidateBarView? = nil)",
            in: source)

        let hookCalls = hookBody.components(separatedBy: "refreshQuickMenuEntryVisibility(").count - 1
        XCTAssertEqual(hookCalls, 1, "the visibility hook must be wired exactly once")

        let hookPosition = try XCTUnwrap(
            hookBody.range(of: "refreshQuickMenuEntryVisibility(")?.lowerBound,
            "the visibility hook call must exist at refreshPasteToolbar entry"
        )
        let guardPosition = try XCTUnwrap(
            hookBody.range(of: "guard controller != nil")?.lowerBound,
            "the controller guard must precede the hook"
        )
        let earlyReturnPosition = try XCTUnwrap(
            hookBody.range(of: "syncT9NumberPadShortcutStrip")?.lowerBound,
            "the shortcut-strip branch must follow the hook"
        )
        XCTAssertLessThan(guardPosition, hookPosition, "hook comes after the controller guard")
        XCTAssertLessThan(hookPosition, earlyReturnPosition, "hook comes before the early-return branch")

        // All other visibility refreshes ride the same function; no second hook
        // may be added to `fillCandidateBar` or `makeCandidateBar`.
        let fillBody = try body(
            ofFunction: "func fillCandidateBar(keepScrollPosition: Bool = false",
            file: "Keyboard/Controllers/KeyboardViewController+CandidateBar.swift")
        XCTAssertFalse(
            fillBody.contains("refreshQuickMenuEntryVisibility"),
            "fillCandidateBar must reach the hook only via its refreshPasteToolbar defer"
        )
        let makeBody = try body(
            ofFunction: "func makeCandidateBar()",
            file: "Keyboard/Controllers/KeyboardViewController+CandidateBar.swift")
        XCTAssertFalse(
            makeBody.contains("setUkQuickMenuVisible"),
            "makeCandidateBar must reach the hook only via its refreshPasteToolbar call"
        )
    }

    // MARK: - Release/teardown direct calls (r3 §4.1 rule 2, dismiss paths #4–#6)

    func testCleanupTransientKeyboardStateForceDismissesTheMenu() throws {
        let cleanupBody = try body(
            ofFunction: "func cleanupTransientKeyboardState",
            file: "Keyboard/Controllers/KeyboardViewController+Bootstrap.swift")
        XCTAssertTrue(
            cleanupBody.contains("forceDismissQuickMenu()"),
            "cleanup path must tear the panel down"
        )
    }

    func testReloadKeyboardForceDismissesTheMenu() throws {
        // UI-107-REMOVE-OPEN-FLASH-001: reloadKeyboard() is now a thin wrapper
        // (no-animation transaction) around reloadKeyboardBody(), which carries
        // the original contract including the quick-menu teardown.
        let source = try sourceFile("Keyboard/Controllers/KeyboardViewController+Presentation.swift")
        let reloadBody = try body(ofFunction: "func reloadKeyboardBody", in: source)
        XCTAssertTrue(
            reloadBody.contains("forceDismissQuickMenu()"),
            "direct reload must tear the panel down"
        )
        let wrapperBody = try body(ofFunction: "func reloadKeyboard()", in: source)
        XCTAssertTrue(
            wrapperBody.contains("reloadKeyboardBody()"),
            "the wrapper must delegate to the contract-bearing body"
        )
    }

    func testForceDismissIsIdempotentByStateGuard() throws {
        let source = try sourceFile("Keyboard/Controllers/KeyboardViewController+QuickMenu.swift")
        let dismissBody = try body(ofFunction: "func forceDismissQuickMenu", in: source)
        XCTAssertTrue(
            dismissBody.contains("case .idle"),
            "forceDismiss must guard on the presentation state (idle is the only no-op)"
        )
    }

    // MARK: - Composition-change non-manual collapse (dismiss path #4)

    func testCompositionChangeCollapsesTheMenuInsideTheVisibilityHook() throws {
        let source = try sourceFile("Keyboard/Controllers/KeyboardViewController+QuickMenu.swift")
        let hookBody = try body(ofFunction: "func refreshQuickMenuEntryVisibility", in: source)
        XCTAssertTrue(
            hookBody.contains("forceDismissQuickMenu()"),
            "a composition change observed by the hook must collapse the menu"
        )
    }

    // MARK: - VoiceOver invariants (design r1 §3.5, r3 §4.3)

    func testMenuOpenHidesCoveredAccessibilityKeepingPathBar() throws {
        let source = try sourceFile("Keyboard/Controllers/KeyboardViewController+QuickMenu.swift")
        XCTAssertTrue(
            source.contains("box.coveredAccessibilityViews = box.coveredKeyRows.compactMap"),
            "covered rows hide from VoiceOver while the compact T9 path bar stays focusable"
        )
        XCTAssertTrue(
            source.contains("restoreCoveredAccessibility"),
            "every dismiss path must restore the covered accessibility"
        )
    }

    // MARK: - Height invariant (design r1 §3.4: overlay only, zero height contact)

    func testQuickMenuControllerTouchesNoHeightConstraints() throws {
        let source = try sourceFile("Keyboard/Controllers/KeyboardViewController+QuickMenu.swift")
        XCTAssertFalse(
            source.contains("heightAnchor"),
            "the menu is a pure overlay: it must not create or touch any height constraint"
        )
        XCTAssertFalse(
            source.contains("keyboardHeightConstraint"),
            "the rotation-priority height lease must stay untouched"
        )
    }

    // MARK: - Entry button (design r1 §3.1: leading brand badge + bridge exclusion)

    func testEntryButtonGeometryIsLeadingBadgeByFullBarHeight() throws {
        let source = try sourceFile("Packages/KeyboardPreviewUI/Sources/KeyboardPreviewUI/CandidateBarView.swift")
        XCTAssertTrue(source.contains("ukQuickMenuEntryButton"), "the leading entry button exists")
        XCTAssertTrue(
            source.contains("wordmarkPointSize"), "entry width follows the Universe wordmark, not a fixed badge")
        XCTAssertFalse(source.contains("ukQuickMenuEntrySeparator"), "the leading entry separator is gone")
        XCTAssertFalse(source.contains("ukEntrySeparator"), "the leading entry separator is gone")
        XCTAssertTrue(source.contains("\"Universe\""), "the idle mark is the Universe wordmark")
        let visibilityBody = try body(ofFunction: "func setUkQuickMenuVisible", in: source)
        XCTAssertTrue(
            visibilityBody.contains("updateUniverseWordmarkFit"),
            "visibility requests must recompute the wordmark slot before showing it"
        )
        let swapBody = try body(ofFunction: "func applyUkQuickMenuEntryVisibility", in: source)
        XCTAssertTrue(
            swapBody.contains("candidateLeadingConstraint"),
            "visibility must release the width and move the candidate viewport clip edge"
        )
        XCTAssertTrue(swapBody.contains("candidateLeadingToBarEdgeConstraint"))
    }

    func testEntryButtonIsExcludedFromTheGestureBridge() throws {
        let source = try sourceFile("Packages/KeyboardPreviewUI/Sources/KeyboardPreviewUI/CandidateBarView.swift")
        let bridgeBody = try body(
            ofFunction: "func receivesTouch(on touched: UIView, for gestureRecognizer: UIGestureRecognizer)",
            in: source)
        XCTAssertTrue(
            bridgeBody.contains("ukQuickMenuEntryButton"),
            "drags/swipes starting on the entry must not be received by bar gestures"
        )
        let shouldReceive = try body(
            ofFunction:
                "func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch)",
            in: source)
        XCTAssertTrue(shouldReceive.contains("receivesTouch"))
    }

    // MARK: - Idle-only entry (PB-016-UK-ENTRY-IDLE-AND-LOGO-FIX-001)

    /// The entry is visible only while the candidate bar is fully idle: any
    /// active preedit/composition or non-empty presented candidates must hide
    /// it. The gate lives in the controller-side pure recompute (single hook);
    /// the bar keeps its paste-chrome/recovery suppression unchanged.
    func testEntryVisibilityRecomputeGatesOnIdleCandidateBar() throws {
        let hookSource = try sourceFile("Keyboard/Controllers/KeyboardViewController+QuickMenu.swift")
        let hookBody = try body(ofFunction: "func refreshQuickMenuEntryVisibility", in: hookSource)
        XCTAssertTrue(
            hookBody.contains("hasActiveComposition"),
            "the hook must gate entry visibility on active preedit/composition")
        XCTAssertTrue(
            hookBody.contains("hasPresentedCandidates"),
            "the hook must gate entry visibility on non-empty presented candidates")

        let visSource = try sourceFile("Keyboard/Views/QuickMenuPanelView.swift")
        let visBody = try body(ofFunction: "static func isVisible", in: visSource)
        XCTAssertTrue(
            visBody.contains("hasActiveComposition") && visBody.contains("hasPresentedCandidates"),
            "the pure recompute must take the composition and candidate gates as inputs")
        XCTAssertTrue(
            visBody.contains("!hasActiveComposition") && visBody.contains("!hasPresentedCandidates"),
            "the pure recompute must fail closed while composition or candidates are active")
    }

    // MARK: - Gateway wiring (PR1 RimeSessionCommandGateway, zero pipeline changes)

    func testSimplificationRowDispatchesThroughTheGateway() throws {
        let source = try sourceFile("Keyboard/Controllers/KeyboardViewController+QuickMenu.swift")
        XCTAssertTrue(
            source.contains("quickMenuSessionCommandConsumer") && source.contains("setOptionOrdered(name:"),
            "the T/S row must ride the PR1 gateway"
        )
    }

    func testLayoutSwitchReselectsSchemaThenRenders() throws {
        let source = try sourceFile("Keyboard/Controllers/KeyboardViewController+QuickMenu.swift")
        XCTAssertTrue(
            source.contains("reselectSchemaOrdered"),
            "layout switch reselects the resolved schema on the active session"
        )
        XCTAssertTrue(source.contains("applyQuickMenuLayoutSchemaResult"))
        XCTAssertTrue(
            source.contains("KeyboardLayoutSettingsKey.layoutStyle"),
            "layout switch writes the shared layout preference"
        )
        XCTAssertTrue(
            source.contains("refreshCachedSettings"),
            "layout switch rides the existing resolveRegistered → applyRealizedRuntimeSelection → reload pipeline"
        )
        let switchBody = try body(ofFunction: "func beginQuickMenuLayoutSwitch", in: source)
        let persist = try XCTUnwrap(switchBody.range(of: "KeyboardLayoutSettingsKey.layoutStyle"))
        let teardown = try XCTUnwrap(switchBody.range(of: "teardownQuickMenuPanel()"))
        let idle = try XCTUnwrap(switchBody.range(of: "box.state = .idle"))
        let reload = try XCTUnwrap(switchBody.range(of: "presentSwitchedLayout"))
        let schema = try XCTUnwrap(switchBody.range(of: "requestLayoutSchema"))
        XCTAssertLessThan(persist.lowerBound, teardown.lowerBound)
        XCTAssertLessThan(teardown.lowerBound, idle.lowerBound)
        XCTAssertLessThan(idle.lowerBound, schema.lowerBound)
        XCTAssertLessThan(schema.lowerBound, reload.lowerBound)
        let present = try body(ofFunction: "func presentSwitchedLayout", in: source)
        XCTAssertTrue(present.contains("refreshCachedSettings"))
        XCTAssertTrue(present.contains("reloadKeyboard()"))
        XCTAssertTrue(present.contains("reapplyStoredSimplificationPreference()"))
    }

    // MARK: - Three-state T/S semantics (r3 §5.1)

    func testSimplificationFailureAnnouncesRollbackWithoutPreferenceWriteBack() throws {
        let source = try sourceFile("Keyboard/Controllers/KeyboardViewController+QuickMenu.swift")
        XCTAssertTrue(source.contains("切换未生效"), "failure must announce the ineffective switch")
        XCTAssertTrue(
            source.contains("recoverSession"),
            "sessionInvalid retries through one recoverSession before reporting failure"
        )
    }

    func testSimplificationPreferenceWritesBackOnlyOnConfirmed() throws {
        let source = try sourceFile("Keyboard/Controllers/KeyboardViewController+QuickMenu.swift")
        let outcomeBody = try body(ofFunction: "func applySimplificationOutcome", in: source)
        XCTAssertTrue(
            outcomeBody.contains("shouldWritePreferenceBack"),
            "preference write-back must be gated on the confirmed branch of the three-state policy"
        )
    }

    func testLightModeWordmarkUsesLabelTint() throws {
        let source = try sourceFile("Packages/KeyboardPreviewUI/Sources/KeyboardPreviewUI/CandidateBarView.swift")
        let tint = try body(ofFunction: "private static var ukQuickMenuEntryTint", in: source)
        XCTAssertTrue(tint.contains(".label"))
        XCTAssertFalse(tint.contains("secondaryLabel"))
        XCTAssertTrue(source.contains("setQuickMenuSettingsVisible"))
        XCTAssertTrue(source.contains("UIHostingController"))
        XCTAssertFalse(source.contains("onOpenQuickMenuSettings"))
        let bridge = try body(
            ofFunction: "func receivesTouch(on touched: UIView, for gestureRecognizer: UIGestureRecognizer)",
            in: source)
        XCTAssertTrue(bridge.contains("touchHitsQuickMenuSettings"))
    }

    func testTrailingButtonClosesQuickMenuBeforeDismissingTheKeyboard() throws {
        let body = try body(
            ofFunction: "func handleCandidateBarTrailingButton()",
            file: "Keyboard/Controllers/KeyboardViewController+CandidateBar.swift")
        let force = try XCTUnwrap(body.range(of: "forceDismissQuickMenu()"))
        let dismiss = try XCTUnwrap(body.range(of: "dismissKeyboard()"))
        XCTAssertLessThan(force.lowerBound, dismiss.lowerBound)
        let beforeKeyboardDismiss = body[..<dismiss.lowerBound]
        XCTAssertTrue(beforeKeyboardDismiss.contains("quickMenuState"))
        XCTAssertTrue(beforeKeyboardDismiss.contains("return"))
        XCTAssertFalse(beforeKeyboardDismiss.contains("dismissKeyboard"))
    }

    func testOpenMenuReusesTrailingChevronAndPinsThePanelToTheScrim() throws {
        let appearance = try body(
            ofFunction: "func updateExpandButtonAppearance",
            file: "Keyboard/Controllers/KeyboardViewController+ExpandedCandidatePanel.swift")
        XCTAssertTrue(appearance.contains("chevron.up") || appearance.contains("quickMenuCollapseImage"))
        XCTAssertTrue(appearance.contains("关闭快捷设置"))
        let source = try sourceFile("Keyboard/Controllers/KeyboardViewController+QuickMenu.swift")
        XCTAssertTrue(source.contains("panel.bottomAnchor.constraint(equalTo: scrim.bottomAnchor)"))
        XCTAssertTrue(source.contains("preferredInitialAccessibilityElement"))
        XCTAssertTrue(source.contains(".clear"))
        XCTAssertFalse(source.contains("keyboardBackgroundColor"))
        XCTAssertTrue(source.contains("hideQuickMenuCoveredKeyRows"))
        XCTAssertTrue(source.contains("restoreQuickMenuCoveredKeyRows"))
        XCTAssertFalse(source.contains("heightAnchor"))
        let focus = try body(ofFunction: "func restoreQuickMenuEntryFocus", in: source)
        XCTAssertTrue(focus.contains("expandButton"))
    }

    func testSettingsLinkReplacesTheResponderChainOpener() throws {
        let bar = try sourceFile("Packages/KeyboardPreviewUI/Sources/KeyboardPreviewUI/CandidateBarView.swift")
        XCTAssertTrue(bar.contains("UIHostingController"))
        XCTAssertTrue(bar.contains("Link(destination:"))
        XCTAssertTrue(bar.contains("universekeyboard://settings"))
        XCTAssertTrue(bar.contains("gearshape"))
        XCTAssertTrue(bar.contains("slider.horizontal.3"))
        XCTAssertTrue(bar.contains(".renderingMode(.template)"))
        XCTAssertTrue(bar.contains("Color(uiColor: .label)"))
        XCTAssertTrue(bar.contains("打开设置"))
        XCTAssertTrue(bar.contains("openSettingsIdentifier"))
        XCTAssertTrue(bar.contains("touchHitsQuickMenuSettings"))
        XCTAssertTrue(bar.contains("barGesturesReceiveTouch"))
        XCTAssertFalse(bar.contains("gestureBridge.quickMenuSettings"))
        XCTAssertFalse(bar.contains("unsafeBitCast"))
        XCTAssertFalse(bar.contains("QuickMenuResponderChainOpener"))
        XCTAssertFalse(bar.contains("QuickMenuOpenIMP"))
        let panel = try sourceFile("Keyboard/Views/QuickMenuPanelView.swift")
        XCTAssertFalse(panel.contains("QuickMenuResponderChainOpener"))
        XCTAssertFalse(panel.contains("QuickMenuOpenIMP"))
        XCTAssertFalse(panel.contains("unsafeBitCast"))
        XCTAssertFalse(panel.contains("openURL:options:completionHandler:"))
        XCTAssertFalse(panel.contains("UIApplication"))
        XCTAssertTrue(panel.contains("universekeyboard://settings"))
        let controller = try sourceFile("Keyboard/Controllers/KeyboardViewController+QuickMenu.swift")
        XCTAssertFalse(controller.contains("QuickMenuResponderChainOpener"))
        XCTAssertFalse(controller.contains("unsafeBitCast"))
        XCTAssertFalse(controller.contains("UIApplication"))
        XCTAssertTrue(controller.contains("reapplyStoredSimplificationPreference"))
        let candidateBar = try sourceFile("Keyboard/Controllers/KeyboardViewController+CandidateBar.swift")
        XCTAssertFalse(candidateBar.contains("openQuickMenuAppSettings"))
        let plist = try sourceFile("config/Info.plist")
        XCTAssertTrue(plist.contains("universekeyboard"))
        let content = try sourceFile("Universe Keyboard/App/ContentView.swift")
        XCTAssertTrue(content.contains(".onOpenURL"))
        XCTAssertTrue(content.contains("selectedTab = .settings"))
    }
}
