import KeyboardCore
import KeyboardPreviewUI
import UIKit
import XCTest

@MainActor
final class KeyboardSurfaceComposerTests: XCTestCase {
    func testSharedAssemblyBuildsTheSameRowCandidateAndPathObjects() {
        let button = KeyboardSurfaceComposer.makeKeyButton(title: "A", characterPointSize: 16, bold: false)
        let row = KeyboardSurfaceComposer.makeEqualWidthRow([button], spacing: 6, horizontalInset: 18)
        XCTAssertEqual(row.axis, .horizontal)
        XCTAssertEqual(row.spacing, 6)
        XCTAssertEqual(row.arrangedSubviews.first, button)
        XCTAssertEqual(row.layoutMargins.left, 18)

        let bar = KeyboardSurfaceComposer.makeCandidateBar(
            backgroundColor: .clear,
            interactionTarget: nil,
            expandAction: #selector(NSObject.description)
        )
        XCTAssertTrue(bar.collectionView.isDescendant(of: bar))

        let path = KeyboardSurfaceComposer.makePathBar(
            height: 34, target: nil, selectAction: #selector(NSObject.description))
        XCTAssertTrue(path.subviews.contains(where: { $0 is UICollectionView }))
    }

    /// 默认不显示地球键。九键表情与「中」同宽，26 键四行等高。候选栏不含拼音。
    func testPreviewMatchesProductionGlobeCandidateAndRowGeometry() {
        let twentySix = laidOut(layout: .twentySixKey, paths: [])
        XCTAssertEqual(twentySix.candidateBar.collectionView.numberOfItems(inSection: 0), 3)
        // 不需要切换键盘时不渲染地球键，也不留空位。
        XCTAssertNil(twentySix.button(identifier: "globe"))
        let rowHeights = ["q", "a", "z", "space"].compactMap { twentySix.button(identifier: $0)?.bounds.height }
        XCTAssertEqual(rowHeights.count, 4)
        XCTAssertEqual(rowHeights.max()! - rowHeights.min()!, 0, accuracy: 0.5)

        let nine = laidOut(layout: .nineKey, paths: KeyboardPreviewSnapshot.samplePaths)
        XCTAssertNil(nine.button(identifier: "globe"))
        let emoji = nine.button(identifier: "emoji")!.bounds.width
        let zhong = nine.button(identifier: "mode")!.bounds.width
        XCTAssertEqual(emoji, zhong, accuracy: 0.5)
        XCTAssertGreaterThan(emoji, 0)

        // 需要切换键盘时地球键出现，且与九键表情键同宽。
        let withGlobe = laidOut(
            layout: .nineKey, paths: KeyboardPreviewSnapshot.samplePaths, needsInputModeSwitchKey: true)
        let globe = withGlobe.button(identifier: "globe")
        XCTAssertNotNil(globe)
        XCTAssertEqual(globe?.isHidden, false)
        XCTAssertEqual(
            globe?.bounds.width ?? 0, withGlobe.button(identifier: "emoji")?.bounds.width ?? -1, accuracy: 0.5)
    }

    private func laidOut(
        layout: KeyboardLayoutStyle, paths: [String], needsInputModeSwitchKey: Bool = false
    ) -> KeyboardSurfaceView {
        let snapshot = KeyboardPreviewSnapshot(
            layout: layout,
            rowHeight: 45,
            interfaceStyle: .light,
            candidateTier: 17,
            keyStyle: CharacterKeyStyle(
                size: 17, bold: false, chinese26: .upper, chinese9: .upper, english26: .followShift),
            shiftActive: false,
            composition: KeyboardPreviewSnapshot.sampleComposition,
            candidates: KeyboardPreviewSnapshot.sampleCandidates,
            paths: paths,
            metrics: KeyboardKeyMetrics(
                characterPointSize: 17, functionPointSize: 15, spacePointSize: 14, symbolPointSize: 22,
                cornerRadius: 9, bold: false, rowHeight: 45, horizontalSpacing: 6, verticalSpacing: 8,
                groupSpacing: 10, liquidGlassEnabled: false),
            accessibilityLabel: KeyboardPreviewSnapshot.accessibilityDescription,
            needsInputModeSwitchKey: needsInputModeSwitchKey
        )
        let surface = KeyboardSurfaceView(frame: .zero)
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 360))
        host.addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            surface.topAnchor.constraint(equalTo: host.topAnchor),
            surface.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        surface.apply(snapshot, environment: PreviewEnvironment(snapshot: snapshot))
        let fitting = surface.systemLayoutSizeFitting(
            CGSize(width: 402, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        host.frame.size.height = fitting.height
        host.layoutIfNeeded()
        return surface
    }
}
