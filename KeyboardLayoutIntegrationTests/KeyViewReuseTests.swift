import KeyboardPreviewUI
import UIKit
import XCTest

@testable import KeyboardCore

/// PERF-106-PHASE2-001 (item 2): key views must survive a page/mode switch
/// instead of being rebuilt from scratch, and the visible key-cap set must
/// match a fresh rebuild exactly (titles, accessibility labels, state).
nonisolated final class KeyViewReuseTests: XCTestCase {
    /// UI-107-REMOVE-OPEN-FLASH-001: a rebuild routed through an active UIKit
    /// animation transaction must not leave implicit animations on the reused
    /// key buttons, and animations must stay enabled for unrelated callers.
    @MainActor
    func testReloadKeyboardInsideAnimationTransactionLeavesNoImplicitAnimations() throws {
        let owner = ReuseLayoutController()
        owner.loadViewIfNeeded()
        var state = KeyboardState()
        state.inputMode = .english
        owner.controller = KeyboardController(state: state)
        owner.cachedLayoutStyle = .twentySixKey
        owner.cachedT9ReadinessMatched = true
        owner.view.frame = CGRect(x: 0, y: 0, width: 390, height: owner.preferredKeyboardHeight)
        owner.setupRootStack()
        owner.reloadKeyboard()
        let firstPage = keyButtons(in: owner.rootStack)
        XCTAssertFalse(firstPage.isEmpty)

        XCTAssertTrue(UIView.areAnimationsEnabled)
        // The rebuild runs inside the caller's animation block; the wrapper
        // restores the caller's animation state on exit, so the observable
        // invariant is: no lingering layer animations on any rebuilt key.
        UIView.animate(withDuration: 0.3) {
            owner.controller.state.currentPage = .numbers
            owner.reloadKeyboard()
        }
        XCTAssertTrue(UIView.areAnimationsEnabled)

        let after = keyButtons(in: owner.rootStack)
        XCTAssertFalse(after.isEmpty)
        for button in after {
            XCTAssertNil(button.layer.animationKeys(), "no layer animations may linger on a key button")
            let titleLabel = try XCTUnwrap(button.titleLabel)
            XCTAssertNil(titleLabel.layer.animationKeys(), "no layer animations may linger on a key label")
        }
    }

    @MainActor
    func testKeyViewsAreReusedAcrossPageSwitchAndMatchFreshRebuild() throws {
        let owner = ReuseLayoutController()
        owner.loadViewIfNeeded()
        var state = KeyboardState()
        state.inputMode = .english
        owner.controller = KeyboardController(state: state)
        owner.cachedLayoutStyle = .twentySixKey
        owner.cachedT9ReadinessMatched = true
        owner.view.frame = CGRect(x: 0, y: 0, width: 390, height: owner.preferredKeyboardHeight)
        owner.setupRootStack()
        owner.reloadKeyboard()

        let before = keyButtons(in: owner.rootStack)
        XCTAssertFalse(before.isEmpty)

        // One page switch: letters -> numbers.
        owner.controller.state.currentPage = .numbers
        owner.reloadKeyboard()
        let after = keyButtons(in: owner.rootStack)
        XCTAssertFalse(after.isEmpty)

        let beforeIDs = Set(before.map(ObjectIdentifier.init))
        let reused = after.filter { beforeIDs.contains(ObjectIdentifier($0)) }
        XCTAssertFalse(
            reused.isEmpty,
            "at least one existing UIControl/key view must be reused across the page switch")

        // Fresh reference: a newly built controller in the same end state.
        let reference = ReuseLayoutController()
        reference.loadViewIfNeeded()
        var referenceState = KeyboardState()
        referenceState.inputMode = .english
        referenceState.currentPage = .numbers
        reference.controller = KeyboardController(state: referenceState)
        reference.cachedLayoutStyle = .twentySixKey
        reference.cachedT9ReadinessMatched = true
        reference.view.frame = CGRect(
            x: 0, y: 0, width: 390, height: reference.preferredKeyboardHeight)
        reference.setupRootStack()
        reference.reloadKeyboard()

        XCTAssertEqual(
            visibleSignatures(of: owner),
            visibleSignatures(of: reference),
            "titles/accessibility labels/press state must equal a fresh rebuild")

        // Second switch back to letters must also reuse.
        owner.controller.state.currentPage = .letters
        owner.reloadKeyboard()
        let back = keyButtons(in: owner.rootStack)
        let afterIDs = Set(after.map(ObjectIdentifier.init))
        XCTAssertFalse(
            back.filter { afterIDs.contains(ObjectIdentifier($0)) }.isEmpty,
            "switching back must also reuse the pooled views")
    }

    /// Quantifies the reuse win: after the first build, a page switch must
    /// allocate (almost) no new key buttons — the recycled pool covers the
    /// next page. Recorded as the row-rebuild measurement for the report.
    @MainActor
    func testPageSwitchAllocatesFewerKeyButtonsThanAFullRebuild() throws {
        let owner = ReuseLayoutController()
        owner.loadViewIfNeeded()
        var state = KeyboardState()
        state.inputMode = .english
        owner.controller = KeyboardController(state: state)
        owner.cachedLayoutStyle = .twentySixKey
        owner.cachedT9ReadinessMatched = true
        owner.view.frame = CGRect(x: 0, y: 0, width: 390, height: owner.preferredKeyboardHeight)
        owner.setupRootStack()
        owner.reloadKeyboard()
        let initialButtons = keyButtons(in: owner.rootStack)
        let initialCount = initialButtons.count

        owner.controller.state.currentPage = .numbers
        owner.reloadKeyboard()
        let numbersCount = keyButtons(in: owner.rootStack).count

        owner.controller.state.currentPage = .letters
        owner.reloadKeyboard()
        let backCount = keyButtons(in: owner.rootStack).count
        XCTAssertEqual(backCount, initialCount, "switching back must rebuild the same letters page")

        // Reuse measurement: every button alive after the round trip must be
        // one of the buttons allocated by the first build. On the baseline a
        // page switch allocated a complete fresh set; with the pool the number
        // of distinct buttons ever created stays equal to the first page.
        let finalIDs = Set(keyButtons(in: owner.rootStack).map(ObjectIdentifier.init))
        let initialIDs = Set(
            initialButtons.map(ObjectIdentifier.init))
        XCTAssertFalse(finalIDs.isEmpty)
        // Baseline (clearAllRows + rebuild) allocates a full set per switch:
        // 32 buttons for letters, then again for numbers, then again for
        // letters = 96 allocations. With the pool the round trip allocates
        // only the handful of buttons the numbers page needs beyond what the
        // letters page contributed (measured: 1 of 32 on this fixture).
        let newlyAllocated = finalIDs.subtracting(initialIDs).count
        XCTAssertLessThan(
            newlyAllocated, initialCount / 4,
            "a page switch must allocate at most a quarter of a full rebuild; "
                + "allocated \(newlyAllocated) of \(initialCount)")
        XCTAssertLessThanOrEqual(numbersCount, initialCount)
    }

    /// B1 (code-r2): a nine-key -> 26-key round trip must not leave a recycled
    /// chrome button carrying the nine-key disabled/dimmed state. The nine-key
    /// select-pinyin button is legitimately disabled at 0.45 alpha when its
    /// pinyin path list is empty; the controller keeps a reference to it, so a
    /// pool that recycles it hands that state to a visible 26-key row.
    @MainActor
    func testNineKeyRoundTripLeavesVisibleKeysFullyInteractive() throws {
        let owner = ReuseLayoutController()
        owner.loadViewIfNeeded()
        var state = KeyboardState()
        state.inputMode = .chinese
        owner.controller = KeyboardController(state: state)
        owner.controller.usesT9InputSemantics = true
        owner.cachedLayoutStyle = .nineKey
        owner.cachedT9ReadinessMatched = true
        owner.view.frame = CGRect(x: 0, y: 0, width: 390, height: owner.preferredKeyboardHeight)
        owner.setupRootStack()
        owner.reloadKeyboard()
        let nineKeyButtons = keyButtons(in: owner.rootStack)
        XCTAssertFalse(nineKeyButtons.isEmpty, "the nine-key page must build keys")

        // The nine-key page leaves its select-pinyin button disabled/dimmed
        // (no pinyin paths in this fixture); that state is legitimate there.
        XCTAssertTrue(
            nineKeyButtons.contains { !$0.isEnabled || $0.alpha < 1 },
            "precondition: the nine-key chrome leaves a disabled/dimmed key")

        owner.cachedLayoutStyle = .twentySixKey
        owner.controller.usesT9InputSemantics = false
        owner.reloadKeyboard()
        let after = keyButtons(in: owner.rootStack)
        XCTAssertFalse(after.isEmpty, "the 26-key page must build keys")

        for key in after where !key.isUserInteractionEnabled || key.alpha != 1 {
            XCTFail(
                "a visible 26-key button kept the nine-key chrome state: "
                    + "\(key.accessibilityIdentifier ?? key.title(for: .normal) ?? "?") "
                    + "enabled=\(key.isEnabled) alpha=\(key.alpha)")
        }
    }

    @MainActor
    func testPrepareForReuseClearsHiddenAndReenablesInteraction() {
        let button = KeyboardKeyButton(type: .system)
        button.isHidden = true
        button.isUserInteractionEnabled = false
        button.setImage(UIImage(systemName: "shift.fill"), for: .normal)
        button.setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: 22, weight: .regular), forImageIn: .normal)
        button.prepareForReuse()
        XCTAssertFalse(button.isHidden)
        XCTAssertTrue(button.isUserInteractionEnabled)
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(button.alpha, 1)
        XCTAssertNil(button.image(for: .normal))
    }

    @MainActor
    private func keyButtons(in root: UIView) -> [KeyboardKeyButton] {
        descendants(root).compactMap { $0 as? KeyboardKeyButton }
    }

    @MainActor
    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    @MainActor
    private func visibleSignatures(of owner: KeyboardViewController) -> [String] {
        keyButtons(in: owner.rootStack).map { button in
            [
                button.title(for: .normal) ?? "",
                button.accessibilityLabel ?? "",
                button.isHighlighted ? "highlighted" : "normal",
            ].joined(separator: "|")
        }.sorted()
    }
}

@MainActor
private final class ReuseLayoutController: KeyboardViewController {
    override func viewDidLoad() {
        // Layout-only fixture; no engine bootstrap.
    }
}
