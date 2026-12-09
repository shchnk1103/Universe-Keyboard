import KeyboardPreviewUI
import UIKit
import XCTest

/// UI-107-PASTE-CLOSE-HITBOX-001 (design Part A): the paste-preview close
/// control is a 44 × 46 pt target pinned to the trailing edge; every point in
/// that trailing strip closes instead of pasting, and the glyph stays centred.
nonisolated final class PastePreviewCloseHitboxTests: XCTestCase {

    private let targetWidth: CGFloat = 44
    private let targetHeight: CGFloat = 46

    @MainActor
    func testCloseControlUsesTheSpecifiedTargetAndSemantics() throws {
        let view = makePreview()
        let close = try XCTUnwrap(view.findPasteCloseButton())

        XCTAssertEqual(close.bounds.width, targetWidth, accuracy: 0.01)
        XCTAssertEqual(close.bounds.height, targetHeight, accuracy: 0.01)
        XCTAssertEqual(close.frame.maxX, view.bounds.maxX, accuracy: 0.01, "trailing = 0")
        XCTAssertEqual(close.frame.midY, view.bounds.midY, accuracy: 0.01, "vertically centred")
        XCTAssertTrue(view.bounds.contains(close.frame))
        XCTAssertEqual(close.accessibilityIdentifier, "keyboard.paste.preview.close")
        XCTAssertEqual(close.accessibilityLabel, "关闭预览")

        // The 14 pt medium glyph goes through the button's symbol configuration
        // (the public API has no point-size getter).
        XCTAssertNotNil(close.image(for: .normal))
        XCTAssertNotNil(
            close.imageView?.preferredSymbolConfiguration ?? close.configuration?
                .preferredSymbolConfigurationForImage,
            "the xmark must carry the explicit symbol configuration")

        // The text stack ends 4 pt before the close target.
        let stack = try XCTUnwrap(view.subviews.compactMap { $0 as? UIStackView }.first)
        XCTAssertEqual(stack.frame.maxX, close.frame.minX - 4, accuracy: 0.01)
    }

    /// Every point in the trailing strip closes; a point 45 pt from the
    /// trailing edge is still paste.
    @MainActor
    func testTrailingStripClosesAndPointsOutsideItPaste() throws {
        let view = makePreview()
        let close = try XCTUnwrap(view.findPasteCloseButton())
        let centre = CGPoint(x: close.frame.midX, y: close.frame.midY)

        let closePoints = [
            centre,
            CGPoint(x: centre.x - 21, y: centre.y),
            CGPoint(x: centre.x + 21, y: centre.y),
            CGPoint(x: centre.x, y: centre.y - 21),
            CGPoint(x: centre.x, y: centre.y + 21),
            // 20 pt left of the OLD trailing edge (width - 2) now closes too.
            CGPoint(x: view.bounds.maxX - 2 - 20, y: centre.y),
        ]
        for point in closePoints {
            let hit = view.hitTest(point, with: nil)
            XCTAssertTrue(
                hit === close || hit?.isDescendant(of: close) == true,
                "point \(point) must land on the close control, got \(String(describing: hit))")
        }

        // 45 pt from the trailing edge is outside the 44 pt target.
        let pastePoint = CGPoint(x: view.bounds.maxX - 45, y: centre.y)
        let pasteHit = view.hitTest(pastePoint, with: nil)
        XCTAssertTrue(
            pasteHit === view || pasteHit?.isDescendant(of: close) != true,
            "a point outside the close target must stay on the preview (paste)")
        XCTAssertFalse(pasteHit === close)
    }

    /// Dynamic Type overflow must keep the fixed target and still report that
    /// the content no longer fits the bar.
    @MainActor
    func testDynamicTypeOverflowKeepsTheFixedTarget() async throws {
        let view = makePreview()
        let controller = UIViewController()
        controller.loadViewIfNeeded()
        controller.view.addSubview(view)
        var fellBack = false
        view.onCannotFit = { fellBack = true }
        view.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        view.updateTraitsIfNeeded()
        controller.view.layoutIfNeeded()
        for _ in 0..<50 where !fellBack { try await Task.sleep(for: .milliseconds(2)) }

        let close = try XCTUnwrap(view.findPasteCloseButton())
        XCTAssertEqual(close.bounds.width, targetWidth, accuracy: 0.01)
        XCTAssertEqual(close.bounds.height, targetHeight, accuracy: 0.01)
        XCTAssertFalse(view.fitsCandidateBar)
        XCTAssertTrue(fellBack)
    }

    /// VoiceOver frame covers the enlarged bounds.
    @MainActor
    func testVoiceOverFrameCoversTheEnlargedTarget() throws {
        let view = makePreview()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 100))
        window.addSubview(view)
        window.isHidden = false
        view.layoutIfNeeded()
        let close = try XCTUnwrap(view.findPasteCloseButton())

        // VoiceOver reads the button's bounds converted to screen space.
        let frame = UIAccessibility.convertToScreenCoordinates(close.bounds, in: close)
        XCTAssertGreaterThanOrEqual(frame.width, targetWidth - 0.5)
        XCTAssertGreaterThanOrEqual(frame.height, targetHeight - 0.5)
        XCTAssertTrue(frame.contains(CGPoint(x: frame.midX, y: frame.midY)))
        window.isHidden = true
    }

    @MainActor
    private func makePreview() -> PastePreviewView {
        let view = PastePreviewView(summary: "example.com/path", isLink: true)
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 46)
        view.layoutIfNeeded()
        return view
    }
}

extension UIView {
    fileprivate func findPasteCloseButton() -> UIButton? {
        if let button = self as? UIButton,
            accessibilityIdentifier == "keyboard.paste.preview.close"
        {
            return button
        }
        for child in subviews {
            if let found = child.findPasteCloseButton() { return found }
        }
        return nil
    }
}
