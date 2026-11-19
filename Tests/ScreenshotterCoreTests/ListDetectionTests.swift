import CoreGraphics
import ScreenshotterCore
import XCTest

final class ListDetectionTests: XCTestCase {
    let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    /// Inbox-like rows: 1352x40, stacked with no gap, starting at y = 200.
    private func row(_ n: Int, height: CGFloat = 40) -> CGRect {
        CGRect(x: 500, y: 200 + CGFloat(n) * height, width: 1352, height: height)
    }

    // MARK: Recognising an item

    func testRowWithRowsAboveAndBelowIsAListItem() {
        XCTAssertTrue(ListDetection.isListItem(row(3), siblings: [row(1), row(2), row(4), row(5)]))
    }

    func testFirstRowWithRowsOnlyBelowIsAListItem() {
        XCTAssertTrue(ListDetection.isListItem(row(0), siblings: [row(1), row(2)]))
    }

    func testCardsSideBySideAreListItems() {
        let card = { (n: Int) in CGRect(x: 100 + CGFloat(n) * 480, y: 200, width: 440, height: 300) }
        XCTAssertTrue(ListDetection.isListItem(card(1), siblings: [card(0), card(2)]))
    }

    func testAPairIsNotAList() {
        // OK and Cancel.
        let ok = CGRect(x: 500, y: 400, width: 80, height: 28)
        let cancel = CGRect(x: 590, y: 400, width: 80, height: 28)
        XCTAssertFalse(ListDetection.isListItem(ok, siblings: [cancel]))
    }

    func testSiblingsOfOtherSizesDoNotMakeAList() {
        // A row's cells: side by side, different widths.
        let cells = [
            CGRect(x: 500, y: 200, width: 40, height: 20),
            CGRect(x: 540, y: 200, width: 200, height: 20),
            CGRect(x: 1700, y: 200, width: 120, height: 20),
        ]
        XCTAssertFalse(ListDetection.isListItem(CGRect(x: 740, y: 200, width: 880, height: 20), siblings: cells))
    }

    func testFarAwaySiblingsDoNotMakeAList() {
        let far = [row(0).offsetBy(dx: 0, dy: 600), row(0).offsetBy(dx: 0, dy: 700)]
        XCTAssertFalse(ListDetection.isListItem(row(0), siblings: far))
    }

    // MARK: In the pool

    /// The pool on an inbox row, as dumped from a real Gmail page.
    private func inbox(rowIsListItem: Bool, rowSources: CandidateSource = .accessibility) -> CandidatePool {
        let cursor = CGPoint(x: 640, y: 443)
        let rowRect = CGRect(x: 496, y: 423, width: 1352, height: 40)
        return CandidatePool([
            Candidate(rect: CGRect(x: 600, y: 433, width: 122, height: 18), sources: .accessibility, role: "AXStaticText"),
            Candidate(rect: CGRect(x: 590, y: 433, width: 200, height: 20), sources: .accessibility, role: "AXCell"),
            Candidate(rect: rowRect, sources: rowSources, role: "AXRow", isListItem: rowIsListItem),
            // Six rows found by the visual source, cut off at a gap.
            Candidate(rect: CGRect(x: 496, y: 383, width: 1353, height: 241), sources: .visual),
            Candidate(rect: CGRect(x: 496, y: 222, width: 1368, height: 807), sources: .accessibility, role: "AXGroup"),
            Candidate(rect: CGRect(x: 0, y: 72, width: 1920, height: 968), sources: .window),
            Candidate(rect: display, sources: .display),
        ], cursor: cursor, bounds: display)
    }

    func testInboxRowIsTheFirstSelection() {
        let pool = inbox(rowIsListItem: true)
        XCTAssertEqual(pool.candidates[pool.initialIndex!].role, "AXRow")
    }

    func testWithoutListDetectionTheRowLoses() {
        // What happened before: the whole list won.
        let pool = inbox(rowIsListItem: false)
        XCTAssertNotEqual(pool.candidates[pool.initialIndex!].role, "AXRow")
    }

    func testVisualChunkOfRowsIsDropped() {
        let pool = inbox(rowIsListItem: true)
        XCTAssertFalse(pool.candidates.contains { $0.rect.height == 241 })
        // Without a list item it stays: nothing says it is a chunk.
        XCTAssertTrue(inbox(rowIsListItem: false).candidates.contains { $0.rect.height == 241 })
    }

    func testAVisualBoxTheListAgreesWithIsKept() {
        // A box exactly around the list is the list, not a chunk.
        let rowRect = CGRect(x: 496, y: 423, width: 1352, height: 40)
        let listRect = CGRect(x: 496, y: 222, width: 1352, height: 807)
        let pool = CandidatePool([
            Candidate(rect: rowRect, sources: .accessibility, role: "AXRow", isListItem: true),
            Candidate(rect: listRect, sources: .visual),
            Candidate(rect: CGRect(x: 0, y: 72, width: 1920, height: 968), sources: .window),
        ], cursor: CGPoint(x: 640, y: 443), bounds: display)
        XCTAssertTrue(pool.candidates.contains { $0.rect == listRect })
    }

    func testMergingKeepsTheListFlag() {
        let pool = CandidatePool([
            Candidate(rect: row(0), sources: .accessibility, role: "AXRow", isListItem: true),
            Candidate(rect: row(0).insetBy(dx: -1, dy: -1), sources: .visual),
        ], cursor: CGPoint(x: row(0).midX, y: row(0).midY))
        XCTAssertEqual(pool.candidates.count, 1)
        XCTAssertTrue(pool.candidates[0].isListItem)
    }

    func testListFlagRoundTripsThroughJSON() throws {
        let item = Candidate(rect: row(0), sources: .accessibility, role: "AXRow", isListItem: true)
        XCTAssertEqual(try JSONDecoder().decode(Candidate.self, from: JSONEncoder().encode(item)), item)
        let plain = Candidate(rect: row(0), sources: .visual)
        let json = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        XCTAssertFalse(json.contains("listItem"))
    }
}
