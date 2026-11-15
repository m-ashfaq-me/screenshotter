import XCTest
@testable import ScreenshotterCore

final class TextLayoutTests: XCTestCase {
    /// A fragment on a grid of 10 pt characters and 20 pt lines.
    private func piece(_ text: String, column: Int, line: CGFloat) -> TextFragment {
        TextFragment(text: text, rect: CGRect(x: CGFloat(column) * 10, y: line * 20, width: CGFloat(text.count) * 10, height: 14))
    }

    func testEmptyInputGivesEmptyText() {
        XCTAssertEqual(TextLayout.compose([]), "")
    }

    func testLinesComeOutTopToBottomWhateverTheInputOrder() {
        let text = TextLayout.compose([piece("third", column: 0, line: 2), piece("first", column: 0, line: 0), piece("second", column: 0, line: 1)])
        XCTAssertEqual(text, "first\nsecond\nthird")
    }

    func testPiecesOnOneLineAreJoinedLeftToRight() {
        let text = TextLayout.compose([piece("world", column: 6, line: 0), piece("hello", column: 0, line: 0)])
        XCTAssertEqual(text, "hello world")
    }

    func testSlightlyUnevenBaselinesStayOnOneLine() {
        var right = piece("world", column: 6, line: 0)
        right.rect.origin.y += 3
        XCTAssertEqual(TextLayout.compose([piece("hello", column: 0, line: 0), right]), "hello world")
    }

    func testVerticalGapBecomesABlankLine() {
        let text = TextLayout.compose([
            piece("one", column: 0, line: 0), piece("two", column: 0, line: 1),
            piece("three", column: 0, line: 3), piece("four", column: 0, line: 4),
        ])
        XCTAssertEqual(text, "one\ntwo\n\nthree\nfour")
    }

    func testBlankLinesAreCapped() {
        let text = TextLayout.compose([
            piece("one", column: 0, line: 0), piece("two", column: 0, line: 1), piece("far", column: 0, line: 12),
        ])
        XCTAssertEqual(text, "one\ntwo\n\n\nfar")
    }

    func testIndentationIsKept() {
        let text = TextLayout.compose([
            piece("func run() {", column: 0, line: 0),
            piece("if ready {", column: 4, line: 1),
            piece("start()", column: 8, line: 2),
            piece("}", column: 4, line: 3),
            piece("}", column: 0, line: 4),
        ])
        XCTAssertEqual(text, "func run() {\n    if ready {\n        start()\n    }\n}")
    }

    func testCentredLineIsNotIndented() {
        let text = TextLayout.compose([
            piece("Title", column: 10, line: 0),
            piece("a line of body text here.", column: 0, line: 1),
        ])
        XCTAssertEqual(text, "Title\na line of body text here.")
    }

    func testWideGapOnALineBecomesATab() {
        let text = TextLayout.compose([
            piece("Name", column: 0, line: 0), piece("Size", column: 20, line: 0),
            piece("a.png", column: 0, line: 1), piece("12 KB", column: 20, line: 1),
        ])
        XCTAssertEqual(text, "Name\tSize\na.png\t12 KB")
    }

    func testEmptyAndZeroSizedPiecesAreIgnored() {
        let text = TextLayout.compose([piece("", column: 0, line: 0), TextFragment(text: "x", rect: .zero), piece("ok", column: 0, line: 1)])
        XCTAssertEqual(text, "ok")
    }
}
