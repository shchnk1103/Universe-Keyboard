import XCTest

@testable import KeyboardCore

final class KeyboardPreviewMarkerTests: XCTestCase {
    func testRecognizesBothModesAcrossCursorPosition() {
        let token = UUID()
        for mode in [KeyboardPreviewMarker.Mode.heightAdjustment, .stylePreview] {
            let marker = KeyboardPreviewMarker(mode: mode, token: token)
            let text = marker.documentText
            let split = text.index(text.startIndex, offsetBy: text.count / 2)
            XCTAssertEqual(
                KeyboardPreviewMarker.parse(before: String(text[..<split]), after: String(text[split...])), marker)
        }
    }

    func testRejectsMalformedOrEmbeddedMarker() {
        let text = KeyboardPreviewMarker(mode: .stylePreview, token: UUID()).documentText
        XCTAssertNil(KeyboardPreviewMarker.parse(before: "x" + text, after: nil))
        XCTAssertNil(KeyboardPreviewMarker.parse(before: text, after: "x"))
        XCTAssertNil(KeyboardPreviewMarker.parse(before: "universe-keyboard:style-preview:v1:not-a-uuid", after: nil))
        XCTAssertNil(KeyboardPreviewMarker.parse(before: nil, after: nil))
    }
}
