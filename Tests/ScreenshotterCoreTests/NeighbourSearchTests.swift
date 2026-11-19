import CoreGraphics
import ScreenshotterCore
import XCTest

final class NeighbourSearchTests: XCTestCase {
    let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let row = Candidate(rect: CGRect(x: 100, y: 200, width: 300, height: 40), sources: .accessibility)

    // MARK: Probes

    func testProbesStepAwayFromTheEdgeOnTheMiddleLine() {
        let right = NeighbourSearch.probes(from: row.rect, .right, within: display)
        XCTAssertEqual(right.first, CGPoint(x: 406, y: 220))
        XCTAssertTrue(right.allSatisfy { $0.y == 220 })
        XCTAssertEqual(right.map(\.x), right.map(\.x).sorted())

        // y grows downward: "up" is toward smaller y.
        XCTAssertEqual(NeighbourSearch.probes(from: row.rect, .up, within: display).first, CGPoint(x: 250, y: 194))
        XCTAssertEqual(NeighbourSearch.probes(from: row.rect, .down, within: display).first, CGPoint(x: 250, y: 246))
        XCTAssertEqual(NeighbourSearch.probes(from: row.rect, .left, within: display).first, CGPoint(x: 94, y: 220))
    }

    func testProbesStopAtTheDisplayEdgeAndTheLimit() {
        let atEdge = CGRect(x: 1400, y: 200, width: 38, height: 40)
        XCTAssertTrue(NeighbourSearch.probes(from: atEdge, .right, within: display).isEmpty)
        XCTAssertTrue(NeighbourSearch.probes(from: row.rect, .left, within: display).allSatisfy(display.contains))
        XCTAssertEqual(NeighbourSearch.probes(from: row.rect, .right, within: display, limit: 5).count, 5)
    }

    func testProbesNeverSkipASiblingOfSimilarSize() {
        // Vertical strides stay below the row's height, so every 40 pt row
        // below gets at least one probe.
        let points = NeighbourSearch.probes(from: row.rect, .down, within: display)
        let gaps = zip(points, points.dropFirst()).map { $1.y - $0.y }
        XCTAssertLessThanOrEqual(gaps.max() ?? 0, 40)
    }

    // MARK: Matching

    func testMatchPicksTheSiblingAndIgnoresItsContainers() {
        let probe = CGPoint(x: 250, y: 266)
        let next = Candidate(rect: CGRect(x: 100, y: 246, width: 300, height: 40), sources: .accessibility)
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 110, y: 256, width: 80, height: 20), sources: .accessibility),   // its label
            next,
            Candidate(rect: CGRect(x: 100, y: 100, width: 300, height: 600), sources: .accessibility), // the list
            Candidate(rect: CGRect(x: 50, y: 50, width: 900, height: 700), sources: .window),
            Candidate(rect: display, sources: .display),
        ], cursor: probe)
        let found = NeighbourSearch.match(in: pool, from: row, level: row.rect.size)
        XCTAssertEqual(found?.candidate.rect, next.rect)
        XCTAssertEqual(found?.distance ?? 1, 0, accuracy: 0.0001)
    }

    func testMatchFindsNothingInAGap() {
        // Only containers of the selection are under the probe.
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 100, y: 100, width: 300, height: 600), sources: .accessibility),
            Candidate(rect: display, sources: .display),
        ], cursor: CGPoint(x: 250, y: 243))
        XCTAssertNil(NeighbourSearch.match(in: pool, from: row, level: row.rect.size))
    }

    func testMatchLeavesOtherWindowsAloneUnlessAWindowIsSelected() {
        let other = Candidate(rect: CGRect(x: 500, y: 100, width: 600, height: 500), sources: .window)
        let pool = CandidatePool([other, Candidate(rect: display, sources: .display)], cursor: CGPoint(x: 600, y: 220))
        XCTAssertNil(NeighbourSearch.match(in: pool, from: row, level: row.rect.size))

        let window = Candidate(rect: CGRect(x: 0, y: 100, width: 450, height: 500), sources: .window)
        XCTAssertEqual(NeighbourSearch.match(in: pool, from: window, level: window.rect.size)?.candidate.rect, other.rect)
    }

    // MARK: Pinch

    func testPinchStepsOncePerThreshold() {
        var pinch = PinchStepper()
        XCTAssertEqual(pinch.feed(magnification: 0.1, gestureBegan: true), 0)
        XCTAssertEqual(pinch.feed(magnification: 0.12), 1)
        XCTAssertEqual(pinch.feed(magnification: 0.45), 2)
    }

    func testPinchReversingStartsOver() {
        var pinch = PinchStepper()
        XCTAssertEqual(pinch.feed(magnification: 0.19, gestureBegan: true), 0)
        XCTAssertEqual(pinch.feed(magnification: -0.1), 0)
        XCTAssertEqual(pinch.feed(magnification: -0.11), -1)
        // A new gesture forgets what the last one left over.
        XCTAssertEqual(pinch.feed(magnification: 0.15, gestureBegan: true), 0)
    }
}
