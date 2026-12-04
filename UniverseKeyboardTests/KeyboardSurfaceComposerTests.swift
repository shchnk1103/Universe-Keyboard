import KeyboardPreviewUI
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
}
