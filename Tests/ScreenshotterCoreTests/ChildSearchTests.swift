import CoreGraphics
import ScreenshotterCore
import XCTest

final class ChildSearchTests: XCTestCase {
    let list = CGRect(x: 500, y: 200, width: 1000, height: 600)
    private func row(_ n: Int) -> CGRect { CGRect(x: 500, y: 210 + CGFloat(n) * 40, width: 1000, height: 40) }

    private func pool(at point: CGPoint, _ rects: [(CGRect, CandidateSource)]) -> CandidatePool {
        CandidatePool(rects.map { Candidate(rect: $0.0, sources: $0.1) }, cursor: point)
    }

    func testProbesGoInReadingOrder() {
        let points = ChildSearch.probes(in: list)
        XCTAssertEqual(points.first, CGPoint(x: list.minX + 10, y: list.minY + 10))
        // Each row left to right, rows top to bottom.
        for (a, b) in zip(points, points.dropFirst()) {
            XCTAssertTrue(b.y > a.y || (b.y == a.y && b.x > a.x))
        }
        XCTAssertTrue(points.allSatisfy { list.contains($0) })
    }

    func testProbesInASmallBoxStayInside() {
        let small = CGRect(x: 0, y: 0, width: 20, height: 14)
        let points = ChildSearch.probes(in: small)
        XCTAssertFalse(points.isEmpty)
        XCTAssertTrue(points.allSatisfy { small.contains($0) })
    }

    func testChildIsTheRowNotTheCellInsideIt() {
        let point = CGPoint(x: 520, y: 225)
        let cell = CGRect(x: 510, y: 215, width: 200, height: 20)
        let found = ChildSearch.child(in: pool(at: point, [(cell, .accessibility), (row(0), .accessibility), (list, .accessibility)]), of: list)
        XCTAssertEqual(found?.rect, row(0))
    }

    func testWrapperOfTheSameSizeIsPassedThrough() {
        let point = CGPoint(x: 520, y: 225)
        let wrapper = list.insetBy(dx: 4, dy: 4)
        let found = ChildSearch.child(in: pool(at: point, [(row(0), .accessibility), (wrapper, .accessibility), (list, .accessibility)]), of: list)
        XCTAssertEqual(found?.rect, row(0))
    }

    func testSpecksAndOutsideBoxesAreNotChildren() {
        let point = CGPoint(x: 504, y: 204)
        let dot = CGRect(x: 502, y: 202, width: 6, height: 6)
        let around = list.insetBy(dx: -20, dy: -20)
        XCTAssertNil(ChildSearch.child(in: pool(at: point, [(dot, .visual), (around, .accessibility), (list, .accessibility)]), of: list))
    }

    func testWindowIsNeverAChild() {
        let parent = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let window = CGRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertNil(ChildSearch.child(in: pool(at: CGPoint(x: 200, y: 200), [(window, .window)]), of: parent))
    }

    // MARK: The trail

    private func candidate(_ rect: CGRect) -> Candidate { Candidate(rect: rect, sources: .accessibility) }

    func testOutThenInComesBackToTheSameChild() {
        var trail = ZoomTrail()
        let third = candidate(row(3)), parent = candidate(list)
        trail.zoomedOut(from: third, to: parent)
        XCTAssertEqual(trail.childToRevisit(from: list), third)
        trail.zoomedIn(from: parent, to: third)
        // And `=` goes back up to the same parent.
        XCTAssertEqual(trail.parentToRevisit(from: row(3)), parent)
        XCTAssertNil(trail.childToRevisit(from: row(3)))
    }

    func testInThenOutComesBackToTheSameParent() {
        var trail = ZoomTrail()
        let parent = candidate(list), first = candidate(row(0))
        trail.zoomedIn(from: parent, to: first)
        XCTAssertEqual(trail.parentToRevisit(from: row(0)), parent)
        trail.zoomedOut(from: first, to: parent)
        XCTAssertEqual(trail.childToRevisit(from: list), first)
        XCTAssertTrue(trail.parents.isEmpty)
    }

    func testTrailIsForgottenWhenTheBoxChangesOtherwise() {
        var trail = ZoomTrail()
        trail.zoomedOut(from: candidate(row(3)), to: candidate(list))
        // The user hovered or pressed an arrow: a different box.
        XCTAssertNil(trail.childToRevisit(from: list.offsetBy(dx: 0, dy: 700)))
        // Zooming from there starts a fresh trail.
        let elsewhere = candidate(row(0).offsetBy(dx: 0, dy: 700))
        trail.zoomedOut(from: elsewhere, to: candidate(list.offsetBy(dx: 0, dy: 700)))
        XCTAssertEqual(trail.children, [elsewhere])
    }

    func testSeveralLevelsRetraceInOrder() {
        var trail = ZoomTrail()
        let cell = candidate(CGRect(x: 510, y: 335, width: 200, height: 20))
        let rowThree = candidate(row(3)), parent = candidate(list)
        trail.zoomedOut(from: cell, to: rowThree)
        trail.zoomedOut(from: rowThree, to: parent)
        XCTAssertEqual(trail.childToRevisit(from: list), rowThree)
        trail.zoomedIn(from: parent, to: rowThree)
        XCTAssertEqual(trail.childToRevisit(from: row(3)), cell)
    }
}
