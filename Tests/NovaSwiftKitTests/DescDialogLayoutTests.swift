import XCTest
@testable import NovaSwiftKit

/// 0x004982a0.
final class DescDialogLayoutTests: XCTestCase {

    func testPictureSelection() {
        XCTAssertFalse(DescDialogLayout.usesPicture(graphicID: nil))
        XCTAssertFalse(DescDialogLayout.usesPicture(graphicID: 127))
        XCTAssertTrue(DescDialogLayout.usesPicture(graphicID: 128))
    }

    /// DITL 3003 text item is 262 px.
    func testShrink() {
        // Short text counts as at least 0x30 px.
        XCTAssertEqual(DescDialogLayout.shrink(textHeight: 20, textItemHeight: 262), 262 - 48 - 16)
        XCTAssertEqual(DescDialogLayout.shrink(textHeight: 100, textItemHeight: 262), 146)
        XCTAssertEqual(DescDialogLayout.shrink(textHeight: 262, textItemHeight: 262), 0)
        XCTAssertEqual(DescDialogLayout.shrink(textHeight: 400, textItemHeight: 262), 0)
        // The original's formula grows the dialog within 16 px.
        XCTAssertEqual(DescDialogLayout.shrink(textHeight: 255, textItemHeight: 262), -9)
    }
}
