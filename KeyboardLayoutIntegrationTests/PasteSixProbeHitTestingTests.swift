import KeyboardCore
import KeyboardPreviewUI
import UIKit
import XCTest

nonisolated final class PasteSixProbeHitTestingTests: XCTestCase {
    @MainActor
    func testRootSiblingEntryAndPanelControlsWinHitTestingWithoutBlockingQuickMenu() throws {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 160))
        let bar = CandidateBarView(
            backgroundColor: .clear,
            interactionTarget: nil,
            expandAction: NSSelectorFromString("unusedExpandAction")
        )
        bar.frame = CGRect(x: 0, y: 0, width: 390, height: 46)
        root.addSubview(bar)
        bar.setUkQuickMenuVisible(true)

        var entryTapCount = 0
        let entry = PasteSixProbeChrome.installEntryButton(in: root, beside: bar) {
            entryTapCount += 1
        }
        root.layoutIfNeeded()
        bar.layoutIfNeeded()

        XCTAssertFalse(bar.ukQuickMenuEntryButton.isHidden)
        XCTAssertTrue(entry.superview === root, "PB6 must be a sibling, outside CandidateBarView.hitTest.")
        let entryPoint = root.convert(CGPoint(x: entry.bounds.midX, y: entry.bounds.midY), from: entry)
        XCTAssertTrue(root.hitTest(entryPoint, with: nil) === entry)
        entry.sendActions(for: .touchUpInside)
        XCTAssertEqual(entryTapCount, 1)

        let menuPoint = root.convert(
            CGPoint(x: bar.ukQuickMenuEntryButton.bounds.midX, y: bar.ukQuickMenuEntryButton.bounds.midY),
            from: bar.ukQuickMenuEntryButton
        )
        XCTAssertTrue(root.hitTest(menuPoint, with: nil) === bar.ukQuickMenuEntryButton)
        XCTAssertTrue(bar.ukQuickMenuEntryButton.isEnabled)
        XCTAssertFalse(
            (bar.ukQuickMenuEntryButton.actions(forTarget: bar, forControlEvent: .touchUpInside) ?? []).isEmpty,
            "The Universe entry must retain its tap action."
        )

        let panel = PasteSixProbePanel(onClose: {})
        panel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            panel.topAnchor.constraint(equalTo: root.topAnchor),
            panel.widthAnchor.constraint(equalToConstant: 250),
            panel.heightAnchor.constraint(equalToConstant: 98),
        ])
        root.layoutIfNeeded()
        let runButton = try XCTUnwrap(findView(in: panel, identifier: "pasteSixProbe.run") as? UIButton)
        let runPoint = root.convert(CGPoint(x: runButton.bounds.midX, y: runButton.bounds.midY), from: runButton)
        XCTAssertTrue(root.hitTest(runPoint, with: nil) === runButton)
    }

    @MainActor
    func testControllerInstallsAndReplacesRootSiblingEntryAfterViewLoad() throws {
        setenv("UK_DEBUG_PASTE_PROBE", "1", 1)
        defer { unsetenv("UK_DEBUG_PASTE_PROBE") }
        let owner = PasteSixProbeHitTestOwner()
        defer { owner.closePasteSixProbePanel() }
        owner.loadViewIfNeeded()
        owner.controller = KeyboardController()
        owner.view.frame = CGRect(x: 0, y: 0, width: 390, height: 310)
        owner.setupRootStack()
        owner.reloadKeyboard()
        owner.isKeyboardUIInstalled = true
        owner.view.layoutIfNeeded()

        let firstEntry = try XCTUnwrap(owner.pasteSixProbeEntryButton)
        XCTAssertTrue(firstEntry.superview === owner.view)
        let firstPoint = owner.view.convert(
            CGPoint(x: firstEntry.bounds.midX, y: firstEntry.bounds.midY),
            from: firstEntry
        )
        XCTAssertTrue(owner.view.hitTest(firstPoint, with: nil) === firstEntry)

        firstEntry.sendActions(for: .touchUpInside)
        owner.view.layoutIfNeeded()
        let panel = try XCTUnwrap(owner.pasteSixProbePanel)
        let runButton = try XCTUnwrap(findView(in: panel, identifier: "pasteSixProbe.run") as? UIButton)
        let runPoint = owner.view.convert(
            CGPoint(x: runButton.bounds.midX, y: runButton.bounds.midY),
            from: runButton
        )
        XCTAssertTrue(owner.view.hitTest(runPoint, with: nil) === runButton)
        owner.closePasteSixProbePanel()

        owner.reloadKeyboard()
        owner.view.layoutIfNeeded()
        let replacementEntry = try XCTUnwrap(owner.pasteSixProbeEntryButton)
        XCTAssertFalse(replacementEntry === firstEntry)
        XCTAssertNil(firstEntry.superview, "Rebuilding the bar must remove the old overlay button.")
        XCTAssertTrue(replacementEntry.superview === owner.view)
        owner.closePasteSixProbePanel()
    }

    @MainActor
    private func findView(in root: UIView, identifier: String) -> UIView? {
        if root.accessibilityIdentifier == identifier { return root }
        for child in root.subviews {
            if let match = findView(in: child, identifier: identifier) { return match }
        }
        return nil
    }
}

@MainActor
private final class PasteSixProbeHitTestOwner: KeyboardViewController {
    override func viewDidLoad() {}
}
