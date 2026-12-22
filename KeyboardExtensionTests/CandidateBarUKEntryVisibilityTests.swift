import KeyboardCore
import KeyboardPreviewUI
import UIKit
import XCTest

/// Real-render coverage for the idle Universe wordmark. The visibility toggle
/// must be a conflict-free two-state swap of the candidate viewport's leading
/// clip edge, and the wordmark must stay visible in dark mode. Width follows
/// the measured text, not the retired 56pt badge.
nonisolated final class CandidateBarUKEntryVisibilityTests: XCTestCase {
    // MARK: - RC1 (geometry, conflict-free two-state swap)

    @MainActor
    func testVisibleEntryGeometryIsConflictFreeTwoStateSwap() throws {
        let f = Fixture(width: 320)
        f.bar.setUkQuickMenuVisible(true)
        f.host.view.layoutIfNeeded()

        // Exactly one active equal leading pin from the viewport to the bar
        // edge is allowed, and only while the entry is hidden. A second
        // anonymous pin keeps the required constraints unsatisfiable whenever
        // the stored swap constraint is toggled.
        XCTAssertEqual(
            Self.activeBarEdgeLeadingPins(in: f.bar).count, 0,
            "the viewport must not keep any active pin to the bar's leading edge while the entry is visible")
        let expectedWidth = CandidateBarView.universeWordmarkSlotWidth(pointSize: 16)
        XCTAssertEqual(f.bar.ukQuickMenuEntryButton.frame.width, expectedWidth, accuracy: 1)
        XCTAssertEqual(f.bar.ukQuickMenuEntryButton.frame.height, 46, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(f.bar.ukQuickMenuEntryButton.bounds.height, 44)
        XCTAssertEqual(
            f.bar.collectionView.frame.minX, f.bar.ukQuickMenuEntryButton.frame.maxX, accuracy: 1)
        XCTAssertNotEqual(f.bar.collectionView.frame.minX, 56, accuracy: 0.01)
        XCTAssertFalse(f.bar.ukQuickMenuEntryButton.isHidden)
        XCTAssertNil(f.bar.subviews.first { $0.accessibilityIdentifier == "ukQuickMenuEntrySeparator" })
        XCTAssertNotNil(f.bar.subviews.first { $0.accessibilityIdentifier == "candidateActionSeparator" })

        f.bar.setUkQuickMenuVisible(false)
        f.host.view.layoutIfNeeded()

        XCTAssertEqual(
            Self.activeBarEdgeLeadingPins(in: f.bar).count, 1,
            "hiding the entry must restore exactly one bar-edge leading pin")
        XCTAssertEqual(f.bar.collectionView.frame.minX, 0, accuracy: 0.01)
        XCTAssertTrue(f.bar.ukQuickMenuEntryButton.isHidden)
    }

    // MARK: - RC2 (dark-mode render)

    @MainActor
    func testUKEntryTitleRendersVisibleGlyphsInDarkMode() throws {
        let f = Fixture(width: 320)
        f.host.traitOverrides.userInterfaceStyle = .dark
        f.bar.setUkQuickMenuVisible(true)
        f.host.view.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // drawHierarchy needs an on-screen render server; unit tests render the
        // host layer tree offscreen instead.
        let renderBounds = CGRect(x: 0, y: 0, width: 320, height: 46)
        let renderer = UIGraphicsImageRenderer(bounds: renderBounds, format: format)
        let image = renderer.image { context in
            f.host.view.layer.render(in: context.cgContext)
        }
        let stripWidth = max(1, Int(f.bar.ukQuickMenuEntryButton.frame.width.rounded(.down)))
        let pixels = try Self.luminanceGrid(of: image, stripWidth: stripWidth, height: 46)

        let background = pixels.sorted()
        let median = background[background.count / 2]
        let glyphPixels = pixels.filter { abs($0 - median) > 0.25 }
        let range = (pixels.max() ?? 0) - (pixels.min() ?? 0)

        XCTAssertGreaterThan(
            glyphPixels.count, 15,
            "the leading badge strip must contain visible mark + wordmark glyph pixels in dark mode")
        XCTAssertGreaterThan(range, 0.5, "the strip must be non-uniform (glyph vs. tray background)")
    }

    // MARK: - RC3 (PB-016-UK-ENTRY-IDLE-AND-LOGO-FIX-001: brand badge slot)

    /// The idle entry is a single-line bold rounded "Universe" wordmark with
    /// 10pt horizontal padding and no icon.
    @MainActor
    func testIdleEntryIsIconlessBoldRoundedUniverseWordmark() throws {
        let f = Fixture(width: 320)
        f.bar.setUkQuickMenuVisible(true)
        f.host.view.layoutIfNeeded()

        let button = f.bar.ukQuickMenuEntryButton
        XCTAssertNil(button.title(for: .normal))
        XCTAssertNil(button.image(for: .normal))
        XCTAssertTrue(button.subviews.compactMap { $0 as? UIImageView }.allSatisfy { $0.isHidden || $0.image == nil })
        let wordmark = try XCTUnwrap(button.subviews.compactMap { $0 as? UILabel }.first)
        XCTAssertEqual(wordmark.attributedText?.string, "Universe")
        XCTAssertEqual(wordmark.font.pointSize, 16)
        XCTAssertEqual(wordmark.font, CandidateBarView.universeWordmarkFont(pointSize: 16))
        XCTAssertEqual(wordmark.lineBreakMode, .byClipping)
        XCTAssertFalse(wordmark.adjustsFontSizeToFitWidth)
        XCTAssertEqual(wordmark.numberOfLines, 1)
        XCTAssertFalse(wordmark.isAccessibilityElement)
        let labelFrame = wordmark.convert(wordmark.bounds, to: button)
        XCTAssertEqual(labelFrame.minX, 10, accuracy: 1)
        XCTAssertEqual(button.bounds.width - labelFrame.maxX, 10, accuracy: 1)
        XCTAssertGreaterThanOrEqual(wordmark.bounds.width + 0.5, wordmark.intrinsicContentSize.width)
        XCTAssertEqual(button.accessibilityIdentifier, "ukQuickMenuEntry")
        XCTAssertEqual(button.accessibilityLabel, "快捷设置")
        XCTAssertEqual(button.accessibilityHint, "打开快捷设置菜单")
        XCTAssertGreaterThanOrEqual(button.bounds.height, 44)
    }

    @MainActor
    func testNarrowBarDropsTo14ptWithoutTruncatingThenHides() throws {
        let wide = CandidateBarView.universeWordmarkSlotWidth(pointSize: 16)
        let compact = CandidateBarView.universeWordmarkSlotWidth(pointSize: 14)
        XCTAssertGreaterThan(wide, compact)
        let zone = KeyboardDesignTokens.CandidateBar.actionZoneWidth

        let compactBar = Fixture(width: wide - 1 + zone)
        compactBar.bar.setUkQuickMenuVisible(true)
        compactBar.host.view.layoutIfNeeded()
        let compactLabel = try XCTUnwrap(
            compactBar.bar.ukQuickMenuEntryButton.subviews.compactMap { $0 as? UILabel }.first)
        XCTAssertFalse(compactBar.bar.ukQuickMenuEntryButton.isHidden)
        XCTAssertEqual(compactLabel.font.pointSize, 14)
        XCTAssertEqual(compactLabel.attributedText?.string, "Universe")
        XCTAssertEqual(compactLabel.lineBreakMode, .byClipping)
        XCTAssertGreaterThanOrEqual(compactLabel.bounds.width + 0.5, compactLabel.intrinsicContentSize.width)

        let hiddenBar = Fixture(width: max(1, compact - 1 + zone))
        hiddenBar.bar.setUkQuickMenuVisible(true)
        hiddenBar.host.view.layoutIfNeeded()
        XCTAssertTrue(hiddenBar.bar.ukQuickMenuEntryButton.isHidden)
        XCTAssertEqual(hiddenBar.bar.collectionView.frame.minX, 0, accuracy: 0.5)
    }

    @MainActor
    func testIdleEntryToggleRemainsConflictFreeAcrossRepeatedSwaps() {
        let f = Fixture(width: 320)
        for _ in 0..<3 {
            f.bar.setUkQuickMenuVisible(true)
            f.host.view.layoutIfNeeded()
            XCTAssertEqual(
                Self.activeBarEdgeLeadingPins(in: f.bar).count, 0,
                "visible state must keep exactly zero bar-edge leading pins")
            f.bar.setUkQuickMenuVisible(false)
            f.host.view.layoutIfNeeded()
            XCTAssertEqual(
                Self.activeBarEdgeLeadingPins(in: f.bar).count, 1,
                "hidden state must restore exactly one bar-edge leading pin")
        }
    }

    /// Light-mode counterpart of RC2: the badge mark + wordmark must render
    /// visible glyph pixels against the light tray.
    @MainActor
    func testIdleEntryBadgeRendersGlyphsInLightMode() throws {
        let f = Fixture(width: 320)
        f.host.traitOverrides.userInterfaceStyle = .light
        f.bar.setUkQuickMenuVisible(true)
        f.host.view.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderBounds = CGRect(x: 0, y: 0, width: 320, height: 46)
        let renderer = UIGraphicsImageRenderer(bounds: renderBounds, format: format)
        let image = renderer.image { context in
            f.host.view.layer.render(in: context.cgContext)
        }
        let stripWidth = max(1, Int(f.bar.ukQuickMenuEntryButton.frame.width.rounded(.down)))
        let pixels = try Self.luminanceGrid(of: image, stripWidth: stripWidth, height: 46)

        let background = pixels.sorted()
        let median = background[background.count / 2]
        let glyphPixels = pixels.filter { abs($0 - median) > 0.2 }
        XCTAssertGreaterThan(
            glyphPixels.count, 15,
            "the leading wordmark strip must contain visible glyph pixels in light mode")
    }

    // MARK: - RC4 (idle-only visibility recomputed by the single hook)

    // The candidates/preedit gates live in the controller-side pure recompute
    // (`QuickMenuEntryVisibility.isVisible`); coverage there rides
    // QuickMenuPanelViewTests + the QuickMenuUIContractTests source contract.

    @MainActor
    func testOpenMenuSettingsLinkHostSitsBesideTheExpandButtonAndStartsHidden() throws {
        let f = Fixture(width: 390)
        let settings = try XCTUnwrap(
            Self.find(KeyboardDesignTokens.QuickMenu.openSettingsIdentifier, in: f.bar) as? QuickMenuSettingsLinkSlot)
        XCTAssertTrue(settings.isHidden)
        XCTAssertEqual(settings.accessibilityIdentifier, KeyboardDesignTokens.QuickMenu.openSettingsIdentifier)
        XCTAssertEqual(settings.accessibilityLabel, "打开设置")
        XCTAssertEqual(settings.linkDestination, QuickMenuSettingsLink.destination)
        XCTAssertEqual(settings.linkDestination, QuickMenuContainingAppLink.settingsURL)
        XCTAssertEqual(settings.linkDestination.absoluteString, "universekeyboard://settings")
        XCTAssertTrue(settings.hostedView.isDescendant(of: settings))
        XCTAssertFalse(settings.isDescendant(of: f.bar.collectionView))
        XCTAssertFalse(f.bar.barGesturesReceiveTouch(on: settings))
        XCTAssertFalse(f.bar.barGesturesReceiveTouch(on: settings.hostedView))
        XCTAssertTrue(f.bar.barGesturesReceiveTouch(on: f.bar.collectionView))
        for recognizer in f.bar.gestureRecognizers ?? [] {
            XCTAssertFalse(recognizer.view === settings || recognizer.view === settings.hostedView)
        }

        f.bar.setQuickMenuSettingsVisible(true)
        f.host.view.layoutIfNeeded()
        XCTAssertFalse(settings.isHidden)
        XCTAssertEqual(settings.bounds.width, 44, accuracy: 0.5)
        XCTAssertEqual(settings.bounds.height, 46, accuracy: 0.5)
        XCTAssertEqual(settings.frame.maxX, f.bar.expandButton.frame.minX, accuracy: 1)
        XCTAssertEqual(f.bar.collectionView.frame.maxX, settings.frame.minX, accuracy: 1)
        XCTAssertTrue(settings.hostingParent === f.host)
        let point = CGPoint(x: settings.frame.midX, y: settings.frame.midY)
        let hit = try XCTUnwrap(f.bar.hitTest(point, with: nil))
        XCTAssertTrue(hit === settings.hostedView || hit.isDescendant(of: settings.hostedView))
        XCTAssertFalse(hit === f.bar.expandButton)
        XCTAssertFalse(hit.isDescendant(of: f.bar.collectionView))
        XCTAssertFalse(f.bar.barGesturesReceiveTouch(on: hit))

        f.bar.setQuickMenuSettingsVisible(false)
        f.host.view.layoutIfNeeded()
        XCTAssertTrue(settings.isHidden)
        XCTAssertEqual(f.bar.collectionView.frame.maxX, f.bar.expandButton.frame.minX, accuracy: 1)
        let closedHit = f.bar.hitTest(point, with: nil)
        XCTAssertFalse(closedHit === settings || closedHit?.isDescendant(of: settings) == true)
    }

    // MARK: - Helpers

    @MainActor
    private static func find(_ identifier: String, in root: UIView) -> UIView? {
        if root.accessibilityIdentifier == identifier { return root }
        for subview in root.subviews {
            if let found = find(identifier, in: subview) { return found }
        }
        return nil
    }

    @MainActor
    private static func activeBarEdgeLeadingPins(in bar: CandidateBarView) -> [NSLayoutConstraint] {
        bar.constraints.filter { constraint in
            constraint.isActive
                && constraint.relation == .equal
                && (constraint.firstItem as? UIView) === bar.collectionView
                && constraint.firstAttribute == .leading
                && (constraint.secondItem as? UIView) === bar
                && constraint.secondAttribute == .leading
        }
    }

    private static func luminanceGrid(of image: UIImage, stripWidth: Int, height: Int) throws -> [Double] {
        guard let cgImage = image.cgImage, cgImage.width >= stripWidth, cgImage.height == height else {
            throw XCTSkip("unexpected rendered bitmap \(image.cgImage.map { "\($0.width)x\($0.height)" } ?? "nil")")
        }
        guard let data = cgImage.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else {
            throw XCTSkip("unreadable rendered bitmap")
        }
        let bytesPerPixel = cgImage.bitsPerPixel / 8
        var luminance: [Double] = []
        luminance.reserveCapacity(stripWidth * height)
        for y in 0..<height {
            for x in 0..<stripWidth {
                let offset = y * cgImage.bytesPerRow + x * bytesPerPixel
                let r = Double(bytes[offset]) / 255
                let g = Double(bytes[offset + 1]) / 255
                let b = Double(bytes[offset + 2]) / 255
                luminance.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
            }
        }
        return luminance
    }

    @MainActor
    private final class Fixture: NSObject, UICollectionViewDataSource {
        let host: UIViewController
        let window: UIWindow
        let bar: CandidateBarView

        init(width: CGFloat) {
            host = UIViewController()
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 46))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = CGRect(x: 0, y: 0, width: width, height: 46)
            host.view.backgroundColor = KeyboardDesignTokens.CandidateActionAppearance.backgroundColor
            bar = CandidateBarView(
                backgroundColor: .clear, interactionTarget: nil, expandAction: NSSelectorFromString("unused"))
            super.init()
            bar.translatesAutoresizingMaskIntoConstraints = false
            host.view.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
                bar.topAnchor.constraint(equalTo: host.view.topAnchor),
            ])
            bar.collectionView.dataSource = self
            (bar.collectionView.collectionViewLayout as? UICollectionViewFlowLayout)?.itemSize =
                CGSize(width: 100, height: KeyboardDesignTokens.CandidateBar.normalCellHeight)
            host.view.layoutIfNeeded()
            bar.collectionView.reloadData()
            bar.collectionView.layoutIfNeeded()
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { 10 }

        func collectionView(
            _ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath
        ) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: CandidateCollectionCell.barReuseIdentifier, for: indexPath)
            (cell as? CandidateCollectionCell)?.configure(
                with: CandidateItem(title: indexPath.item == 0 ? "你好" : "候选\(indexPath.item)", kind: .candidate),
                preferred: indexPath.item == 0, expanded: false)
            return cell
        }
    }
}
