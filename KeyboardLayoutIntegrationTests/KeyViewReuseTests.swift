import UIKit
import XCTest

@testable import KeyboardCore
@testable import KeyboardPreviewUI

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

    /// 符号键在同一次松开里被回收成字母键时，这次松开不能再交新字母。
    @MainActor
    func testReuseKeepsInFlightTouchUpFromInsertingTheNewLetter() {
        let button = KeyboardKeyButton(type: .system)
        let probe = TouchUpInsertProbe()
        button.isSuppressingTrackingTouchUpInsideInsert = true

        button.prepareForReuse()
        button.addTarget(probe, action: #selector(TouchUpInsertProbe.insertKey(_:)), for: .touchUpInside)
        // 这条测试进程里 UIControl/UIButton 的 sendAction 不会真的调用 target
        // （allTargets 正确也一样，见 KeyboardHeightAdjustmentTests）。
        // 真机上 UIKit 会在 touchesEnded 里把 insertKey: 送进这个入口。
        // 这里只替换 super 的实现，让「调用了 super」等于「交了一次字母」。
        // 抑制标记还在时，生产代码会直接 return，不会走到 super。
        let insert = #selector(TouchUpInsertProbe.insertKey(_:))
        let dispatch = InFlightInsertDispatch.install()
        defer { dispatch.restore() }

        button.sendAction(insert, to: probe, for: nil)

        XCTAssertTrue(
            button.isSuppressingTrackingTouchUpInsideInsert,
            "回收不得清掉本次松开的抑制，否则新字母会被交出去")
        XCTAssertEqual(probe.inserts, 0, "同一次松开在回收之后不能再插入")

        button.isSuppressingTrackingTouchUpInsideInsert = false
        button.sendAction(insert, to: probe, for: nil)
        XCTAssertEqual(probe.inserts, 1, "抑制结束后，下一次真正的松开仍要能插入")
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

/// 替换 UIButton 沿继承链找到的 `sendAction:to:forEvent:`。
/// 生产代码在抑制时不调用 super；调用 super 时这里同步执行 target。
private final class InFlightInsertDispatch {
    private let method: Method
    private let original: IMP

    private init(method: Method, original: IMP) {
        self.method = method
        self.original = original
    }

    static func install() -> InFlightInsertDispatch {
        let sel = NSSelectorFromString("sendAction:to:forEvent:")
        guard let method = class_getInstanceMethod(UIButton.self, sel) else {
            preconditionFailure("UIButton 上找不到 sendAction:to:forEvent:")
        }
        let original = method_getImplementation(method)
        let block:
            @convention(block) (
                AnyObject, Selector, AnyObject?, AnyObject?
            ) -> Void = { receiver, action, target, event in
                let callOriginal = unsafeBitCast(
                    original,
                    to: (@convention(c) (AnyObject, Selector, Selector, AnyObject?, AnyObject?) -> Void).self)
                callOriginal(receiver, sel, action, target, event)
                guard let target, target.responds(to: action) else { return }
                _ = target.perform(action, with: receiver)
            }
        method_setImplementation(method, imp_implementationWithBlock(block))
        return InFlightInsertDispatch(method: method, original: original)
    }

    func restore() {
        method_setImplementation(method, original)
    }
}

/// 不用 @MainActor：UIKit 的 sendAction 是同步 objc 调用，
/// MainActor 隔离会把这次插入排到稍后，断言读到的仍是 0。
private final class TouchUpInsertProbe: NSObject {
    private(set) var inserts = 0

    @objc func insertKey(_ sender: UIButton) {
        inserts += 1
    }
}

@MainActor
private final class ReuseLayoutController: KeyboardViewController {
    override func viewDidLoad() {
        // Layout-only fixture; no engine bootstrap.
    }
}
