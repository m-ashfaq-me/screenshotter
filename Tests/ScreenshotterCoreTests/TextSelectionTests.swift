import XCTest
@testable import ScreenshotterCore

final class TextSelectionTests: XCTestCase {
    /// A line of words on a grid of 10 pt characters and 20 pt lines.
    private func line(_ text: String, column: Int = 0, row: CGFloat) -> TextLine {
        var words: [TextFragment] = []
        var x = CGFloat(column) * 10
        for word in text.split(separator: " ") {
            let width = CGFloat(word.count) * 10
            words.append(TextFragment(text: String(word), rect: CGRect(x: x, y: row * 20, width: width, height: 14)))
            x += width + 10
        }
        let rect = words.dropFirst().reduce(words[0].rect) { $0.union($1.rect) }
        return TextLine(rect: rect, words: words)
    }

    private func point(column: CGFloat, row: CGFloat) -> CGPoint {
        CGPoint(x: column * 10 + 2, y: row * 20 + 7)
    }

    private var paragraph: [TextLine] {
        [line("the quick brown fox", row: 0), line("jumps over the lazy", row: 1), line("dog and runs away", row: 2)]
    }

    func testPositionFindsTheWordUnderThePoint() {
        XCTAssertEqual(TextSelection.position(at: point(column: 4, row: 0), in: paragraph), .init(line: 0, word: 1))
        XCTAssertEqual(TextSelection.position(at: point(column: 16, row: 2), in: paragraph), .init(line: 2, word: 3))
    }

    func testPositionSnapsToTheNearestLineAndWord() {
        // Far to the right of the last line, and below it.
        XCTAssertEqual(TextSelection.position(at: CGPoint(x: 900, y: 300), in: paragraph), .init(line: 2, word: 3))
        XCTAssertNil(TextSelection.position(at: CGPoint(x: 900, y: 300), in: paragraph, maxDistance: 6))
        XCTAssertNil(TextSelection.position(at: .zero, in: []))
    }

    func testDragWithinOneLineTakesTheWordsBetween() {
        let ranges = TextSelection.select(paragraph, from: point(column: 4, row: 0), to: point(column: 10, row: 0))
        XCTAssertEqual(ranges, [0: 1...2])
        XCTAssertEqual(TextSelection.text(of: ranges, in: paragraph), "quick brown")
    }

    func testDragAcrossLinesTakesWholeLinesBetween() {
        let ranges = TextSelection.select(paragraph, from: point(column: 10, row: 0), to: point(column: 4, row: 2))
        XCTAssertEqual(ranges, [0: 2...3, 1: 0...3, 2: 0...1])
        XCTAssertEqual(TextSelection.text(of: ranges, in: paragraph), "brown fox\njumps over the lazy\ndog and")
    }

    func testDraggingUpwardsGivesTheSameSelection() {
        let down = TextSelection.select(paragraph, from: point(column: 10, row: 0), to: point(column: 4, row: 2))
        let up = TextSelection.select(paragraph, from: point(column: 4, row: 2), to: point(column: 10, row: 0))
        XCTAssertEqual(down, up)
    }

    func testSidebarBesideTheTextIsLeftOut() {
        // A sidebar 60 characters to the right, on the same rows.
        let lines = paragraph + [line("Inbox", column: 80, row: 0), line("Drafts", column: 80, row: 1), line("Sent", column: 80, row: 2)]
        let ranges = TextSelection.select(lines, from: point(column: 0, row: 0), to: point(column: 16, row: 2))
        XCTAssertEqual(Set(ranges.keys), [0, 1, 2])
    }

    func testIndentedLineBetweenShortLinesIsIncluded() {
        let lines = [line("if x {", row: 0), line("run()", column: 4, row: 1), line("}", row: 2)]
        let ranges = TextSelection.select(lines, from: point(column: 0, row: 0), to: point(column: 0, row: 2))
        XCTAssertEqual(Set(ranges.keys), [0, 1, 2])
        XCTAssertEqual(TextSelection.text(of: ranges, in: lines), "if x {\n    run()\n}")
    }

    func testBlankLinesBetweenParagraphsAreKept() {
        let lines = [line("one", row: 0), line("two", row: 1), line("three", row: 3), line("four", row: 4)]
        let ranges = TextSelection.select(lines, from: point(column: 0, row: 0), to: point(column: 2, row: 4))
        XCTAssertEqual(TextSelection.text(of: ranges, in: lines), "one\ntwo\n\nthree\nfour")
    }

    func testStartingMidLineDoesNotIndentTheFirstLine() {
        let ranges = TextSelection.select(paragraph, from: point(column: 16, row: 0), to: point(column: 0, row: 1))
        XCTAssertEqual(TextSelection.text(of: ranges, in: paragraph), "fox\njumps")
    }

    func testHighlightCoversSelectedWordsAtFullLineHeight() {
        let rects = TextSelection.highlightRects(of: [0: 1...2], in: paragraph)
        XCTAssertEqual(rects, [CGRect(x: 40, y: 0, width: 110, height: 14)])
    }

    func testNoTextGivesNoSelection() {
        XCTAssertTrue(TextSelection.select([], from: .zero, to: CGPoint(x: 10, y: 10)).isEmpty)
        XCTAssertEqual(TextSelection.text(of: [:], in: paragraph), "")
    }
}
