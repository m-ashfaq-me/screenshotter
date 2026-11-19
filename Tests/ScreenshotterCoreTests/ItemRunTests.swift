import CoreGraphics
import ScreenshotterCore
import XCTest

final class ItemRunTests: XCTestCase {
    /// Inbox rows: 1352x40, stacked with no gap.
    private func row(_ n: Int) -> CGRect {
        CGRect(x: 496, y: 223 + CGFloat(n) * 40, width: 1352, height: 40)
    }

    /// The pool at a point inside row `n`: a cell, the row, the list.
    private func pool(atRow n: Int) -> CandidatePool {
        let point = CGPoint(x: 900, y: row(n).midY)
        return CandidatePool([
            Candidate(rect: CGRect(x: 800, y: row(n).minY + 10, width: 400, height: 20), sources: .accessibility, role: "AXCell"),
            Candidate(rect: row(n), sources: .accessibility, role: "AXRow", isListItem: true),
            Candidate(rect: CGRect(x: 496, y: 223, width: 1368, height: 800), sources: .accessibility, role: "AXGroup"),
        ], cursor: point)
    }

    func testShiftDownGrowsThenShiftUpGivesBack() {
        var run = ItemRun(anchor: row(5))
        XCTAssertEqual(run.change(for: .down), .grow(from: row(5)))
        run.add(row(6), .down)
        XCTAssertEqual(run.change(for: .down), .grow(from: row(6)))
        run.add(row(7), .down)
        XCTAssertEqual(run.bounds, row(5).union(row(7)))

        XCTAssertEqual(run.change(for: .up), .shrink)
        run.shrink(.up)
        XCTAssertEqual(run.items, [row(5), row(6)])
        run.shrink(.up)
        XCTAssertEqual(run.items, [row(5)])
        // Back at the anchor: up now grows upward.
        XCTAssertEqual(run.change(for: .up), .grow(from: row(5)))
    }

    func testRunAboveTheAnchorShrinksFromTheTop() {
        var run = ItemRun(anchor: row(5))
        run.add(row(4), .up)
        run.add(row(3), .up)
        XCTAssertEqual(run.items, [row(3), row(4), row(5)])
        XCTAssertEqual(run.change(for: .down), .shrink)
        run.shrink(.down)
        XCTAssertEqual(run.items, [row(4), row(5)])
    }

    func testRowsDoNotGrowSideways() {
        var run = ItemRun(anchor: row(5))
        run.add(row(6), .down)
        XCTAssertEqual(run.change(for: .right), .none)
        XCTAssertEqual(run.change(for: .left), .none)
    }

    func testNextFindsTheRowBelowNotItsCellOrTheList() {
        let run = ItemRun(anchor: row(5))
        XCTAssertEqual(run.next(in: pool(atRow: 6), beyond: row(5), .down), row(6))
    }

    func testNextIgnoresARowAlreadyInTheRun() {
        var run = ItemRun(anchor: row(5))
        run.add(row(6), .down)
        // Probing just past the anchor still lands in row 6.
        XCTAssertNil(run.next(in: pool(atRow: 6), beyond: row(6), .down))
    }

    func testNextIgnoresARowOnTheWrongSide() {
        let run = ItemRun(anchor: row(5))
        XCTAssertNil(run.next(in: pool(atRow: 4), beyond: row(5), .down))
    }

    func testCardsGrowSideways() {
        let card = { (n: Int) in CGRect(x: 100 + CGFloat(n) * 480, y: 200, width: 440, height: 300) }
        var run = ItemRun(anchor: card(0))
        let pool = CandidatePool([Candidate(rect: card(1), sources: .visual)], cursor: CGPoint(x: card(1).midX, y: card(1).midY))
        let next = try! XCTUnwrap(run.next(in: pool, beyond: card(0), .right))
        run.add(next, .right)
        XCTAssertEqual(run.bounds, card(0).union(card(1)))
        XCTAssertEqual(run.change(for: .down), .none)
    }
}
