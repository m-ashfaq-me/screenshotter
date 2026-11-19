import CoreGraphics
import ScreenshotterCore
import XCTest

final class CandidatePoolTests: XCTestCase {
    let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let cursor = CGPoint(x: 400, y: 300)

    private func square(_ side: CGFloat, _ sources: CandidateSource, label: String? = nil) -> Candidate {
        // Centred on the cursor so it always contains it.
        Candidate(rect: CGRect(x: 400 - side / 2, y: 300 - side / 2, width: side, height: side), sources: sources, label: label)
    }

    // MARK: Keeping the level

    func testNearestInSizePicksTheSiblingNotItsContents() {
        // Hovering from one 300x60 row to the next: the row, not its label.
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 380, y: 290, width: 80, height: 20), sources: .accessibility),
            Candidate(rect: CGRect(x: 300, y: 270, width: 300, height: 60), sources: .accessibility),
            Candidate(rect: CGRect(x: 100, y: 100, width: 900, height: 600), sources: .window),
            Candidate(rect: display, sources: .display),
        ], cursor: cursor)
        let index = pool.index(nearestInSize: CGSize(width: 300, height: 60))
        XCTAssertEqual(index.map { pool.candidates[$0].rect.size }, CGSize(width: 300, height: 60))
    }

    func testNearestInSizeComparesShapeNotJustArea() {
        // Same area as the level, different shape: the wide one is the match.
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 350, y: 250, width: 100, height: 100), sources: .accessibility),
            Candidate(rect: CGRect(x: 200, y: 290, width: 400, height: 25), sources: .accessibility),
        ], cursor: cursor)
        let index = pool.index(nearestInSize: CGSize(width: 380, height: 26))
        XCTAssertEqual(index.map { pool.candidates[$0].rect.width }, 400)
    }

    func testNearestInSizeFallsBackToTheClosestThereIs() {
        let pool = CandidatePool([Candidate(rect: display, sources: .display)], cursor: cursor)
        XCTAssertEqual(pool.index(nearestInSize: CGSize(width: 40, height: 40)), 0)
    }

    func testNearestInSizeStaysOnTheCurrentSelectionWhenTheMatchIsClose() {
        let current = CGRect(x: 340, y: 270, width: 120, height: 60)
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 350, y: 272, width: 100, height: 56), sources: .accessibility),
            Candidate(rect: current, sources: .accessibility),
        ], cursor: cursor, rules: {
            var rules = PoolRules()
            rules.mergeIoU = 0.999
            return rules
        }())
        let level = CGSize(width: 104, height: 57)
        XCTAssertEqual(pool.index(nearestInSize: level).map { pool.candidates[$0].rect.width }, 100)
        XCTAssertEqual(pool.index(nearestInSize: level, preferring: current).map { pool.candidates[$0].rect.width }, 120)
        // A much better match still wins.
        let small = CGSize(width: 100, height: 56)
        XCTAssertEqual(pool.index(nearestInSize: small, preferring: current, stickiness: 0.1).map { pool.candidates[$0].rect.width }, 100)
    }

    func testKeepsASelectionTheCursorHasLeft() {
        // The cursor sits in the gap beside a row: the row stays on the dial,
        // between the things that are under the cursor.
        let row = Candidate(rect: CGRect(x: 100, y: 100, width: 200, height: 40), sources: .accessibility, label: "row")
        let list = Candidate(rect: CGRect(x: 80, y: 80, width: 600, height: 400), sources: .accessibility)
        let pool = CandidatePool([list, Candidate(rect: display, sources: .display)], cursor: cursor, keeping: row)
        XCTAssertEqual(pool.candidates.map(\.rect), [row.rect, list.rect, display])
        XCTAssertEqual(pool.index(matching: row.rect), 0)
        XCTAssertEqual(pool.step(from: 0, .larger), 1)

        // Without `keeping` it is dropped like any rectangle not under the cursor.
        XCTAssertEqual(CandidatePool([row, list], cursor: cursor).candidates.map(\.rect), [list.rect])
    }

    // MARK: Filtering

    func testDiscardsSmallRectangles() {
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 395, y: 295, width: 15, height: 40), sources: .accessibility),   // too thin
            Candidate(rect: CGRect(x: 395, y: 295, width: 40, height: 15), sources: .accessibility),
            Candidate(rect: CGRect(x: 395, y: 295, width: 24, height: 24), sources: .accessibility),   // a lone icon
            Candidate(rect: CGRect(x: 395, y: 295, width: 32, height: 16), sources: .accessibility),   // a short label
        ], cursor: cursor)
        XCTAssertEqual(pool.candidates.map(\.rect), [CGRect(x: 395, y: 295, width: 32, height: 16)])
    }

    func testDiscardsRectanglesNotContainingTheCursor() {
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 0, y: 0, width: 100, height: 100), sources: .accessibility),
            square(50, .accessibility),
        ], cursor: cursor)
        XCTAssertEqual(pool.candidates.count, 1)
        XCTAssertEqual(pool.candidates[0].rect.width, 50)
    }

    func testClipsToBoundsBeforeFiltering() {
        // A web page's scroll area is far taller than the screen.
        let page = Candidate(rect: CGRect(x: 0, y: -4000, width: 1440, height: 20000), sources: .accessibility)
        let pool = CandidatePool([page], cursor: cursor, bounds: display)
        XCTAssertEqual(pool.candidates.map(\.rect), [display])
    }

    func testIgnoresNonFiniteAndNegativeRectangles() {
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100), sources: .accessibility),
            Candidate(rect: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 100), sources: .accessibility),
            // Negative size describing the same area as a valid rectangle.
            Candidate(rect: CGRect(x: 450, y: 350, width: -100, height: -100), sources: .visual),
        ], cursor: cursor)
        XCTAssertEqual(pool.candidates.map(\.rect), [CGRect(x: 350, y: 250, width: 100, height: 100)])
    }

    func testEmptyPool() {
        let pool = CandidatePool([], cursor: cursor)
        XCTAssertTrue(pool.isEmpty)
        XCTAssertNil(pool.initialIndex)
        XCTAssertEqual(pool.step(from: 0, .larger), 0)
    }

    // MARK: Sorting and merging

    func testSortsByArea() {
        let pool = CandidatePool([square(300, .window), square(40, .accessibility), square(120, .visual)], cursor: cursor)
        XCTAssertEqual(pool.candidates.map(\.rect.width), [40, 120, 300])
    }

    func testMergesNearIdenticalRectanglesAndUnitesSources() {
        let ax = Candidate(rect: CGRect(x: 300, y: 200, width: 200, height: 200), sources: .accessibility, label: "AXButton")
        let visual = Candidate(rect: CGRect(x: 301, y: 201, width: 199, height: 199), sources: .visual)
        let pool = CandidatePool([visual, ax], cursor: cursor)
        XCTAssertEqual(pool.candidates.count, 1)
        XCTAssertEqual(pool.candidates[0].sources, [.accessibility, .visual])
        // Accessibility frames are exact, so that rectangle is the one kept.
        XCTAssertEqual(pool.candidates[0].rect, ax.rect)
        XCTAssertEqual(pool.candidates[0].label, "AXButton")
    }

    func testKeepsTheRectangleConfirmedByMoreSources() {
        let twoSources = Candidate(rect: CGRect(x: 300, y: 200, width: 200, height: 200), sources: [.window, .visual])
        let oneSource = Candidate(rect: CGRect(x: 302, y: 202, width: 200, height: 200), sources: .accessibility)
        let pool = CandidatePool([oneSource, twoSources], cursor: cursor)
        XCTAssertEqual(pool.candidates.count, 1)
        XCTAssertEqual(pool.candidates[0].rect, twoSources.rect)
        XCTAssertEqual(pool.candidates[0].sources, [.window, .visual, .accessibility])
    }

    func testEqualSourcesKeepTheOuterRectangle() {
        // A card found twice by the visual source: once with its border, once
        // just inside it.
        let outer = Candidate(rect: CGRect(x: 260, y: 200, width: 350, height: 110), sources: .visual)
        let inner = Candidate(rect: CGRect(x: 274, y: 200, width: 336, height: 110), sources: .visual)
        let pool = CandidatePool([inner, outer], cursor: cursor)
        XCTAssertEqual(pool.candidates.map(\.rect), [outer.rect])
    }

    func testDoesNotMergeBelowTheThreshold() {
        // 200x200 against 200x160 inside it: IoU is 0.8.
        let a = Candidate(rect: CGRect(x: 300, y: 200, width: 200, height: 200), sources: .accessibility)
        let b = Candidate(rect: CGRect(x: 300, y: 200, width: 200, height: 160), sources: .visual)
        XCTAssertEqual(CandidatePool.iou(a.rect, b.rect), 0.8, accuracy: 0.0001)
        XCTAssertEqual(CandidatePool([a, b], cursor: cursor).candidates.count, 2)

        // 200x200 against 200x180: IoU is 0.9.
        let c = Candidate(rect: CGRect(x: 300, y: 200, width: 200, height: 180), sources: .visual)
        XCTAssertEqual(CandidatePool([a, c], cursor: cursor).candidates.count, 1)
    }

    func testMaximizedWindowDoesNotSwallowTheDisplay() {
        // Everything below the menu bar: 97% of the screen.
        let window = Candidate(rect: CGRect(x: 0, y: 30, width: 1440, height: 870), sources: .window)
        let screen = Candidate(rect: display, sources: .display)
        let pool = CandidatePool([window, screen], cursor: cursor, bounds: display)
        XCTAssertEqual(pool.candidates.map(\.sources), [.window, .display])
        XCTAssertEqual(pool.step(from: 0, .larger), 1)
    }

    func testFullScreenWindowMergesWithTheDisplay() {
        let window = Candidate(rect: display, sources: .window)
        let visual = Candidate(rect: display, sources: .visual)
        let screen = Candidate(rect: display, sources: .display)
        let pool = CandidatePool([window, visual, screen], cursor: cursor, bounds: display)
        XCTAssertEqual(pool.candidates.count, 1)
        XCTAssertEqual(pool.candidates[0].sources, [.window, .visual, .display])
    }

    func testIoU() {
        let a = CGRect(x: 0, y: 0, width: 10, height: 10)
        XCTAssertEqual(CandidatePool.iou(a, a), 1)
        XCTAssertEqual(CandidatePool.iou(a, CGRect(x: 20, y: 20, width: 10, height: 10)), 0)
        XCTAssertEqual(CandidatePool.iou(a, CGRect(x: 5, y: 0, width: 10, height: 10)), 50.0 / 150.0, accuracy: 0.0001)
    }

    // MARK: Stepping

    func testStopsAreTheDialAsScrollingWalksIt() {
        // Areas 100, 121, 144, 196, 400 (x100).
        let pool = CandidatePool([100, 110, 120, 140, 200].map { square($0, .visual) }, cursor: cursor, rules: noMerge)
        let fromSmallest = pool.stops(through: 0)
        XCTAssertEqual(fromSmallest.indices, [0, 2, 3, 4])
        XCTAssertEqual(fromSmallest.position, 0)
        // A selection that scrolling would skip is still a stop of its own dial.
        let fromSkipped = pool.stops(through: 1)
        XCTAssertEqual(fromSkipped.indices, [0, 1, 3, 4])
        XCTAssertEqual(fromSkipped.position, 1)
        XCTAssertTrue(CandidatePool([], cursor: cursor).stops(through: 0).indices.isEmpty)
    }

    func testStepSkipsCandidatesThatChangeAreaByLessThanThirtyPercent() {
        // Areas 100, 121, 144, 196, 400 (x100).
        let pool = CandidatePool([100, 110, 120, 140, 200].map { square($0, .visual) }, cursor: cursor, rules: noMerge)
        XCTAssertEqual(pool.candidates.count, 5)
        // From 100x100 the next area at least 30% bigger is 120x120 (+44%).
        XCTAssertEqual(pool.step(from: 0, .larger), 2)
        // From 120x120: 140x140 is +36%.
        XCTAssertEqual(pool.step(from: 2, .larger), 3)
        XCTAssertEqual(pool.step(from: 3, .larger), 4)
        // From 200x200 going down: 140x140 is -51%.
        XCTAssertEqual(pool.step(from: 4, .smaller), 3)
        // From 140x140: 120x120 is only -27%, 110x110 is -38%.
        XCTAssertEqual(pool.step(from: 3, .smaller), 1)
    }

    func testEndsOfTheDialAreAlwaysReachable() {
        // A window that nearly fills the display: the display is only 5% bigger.
        let window = Candidate(rect: CGRect(x: 0, y: 40, width: 1440, height: 860), sources: .window)
        let screen = Candidate(rect: display, sources: .display)
        let pool = CandidatePool([window, screen], cursor: cursor, bounds: display, rules: noMerge)
        XCTAssertEqual(pool.candidates.count, 2)
        XCTAssertEqual(pool.step(from: 0, .larger), 1)
        XCTAssertEqual(pool.step(from: 1, .larger), 1)
        XCTAssertEqual(pool.step(from: 1, .smaller), 0)
        XCTAssertEqual(pool.step(from: 0, .smaller), 0)
    }

    func testButtonToFullScreenTakesAHandfulOfSteps() {
        // A plausible accessibility chain with redundant wrappers.
        let chain: [(CGFloat, CGFloat)] = [
            (60, 22), (64, 24), (70, 28), (200, 28), (204, 30), (480, 30),
            (480, 300), (490, 310), (800, 500), (800, 520), (1000, 700), (1000, 728),
        ]
        var raw = chain.map { size in
            Candidate(rect: CGRect(x: 400 - size.0 / 4, y: 300 - size.1 / 2, width: size.0, height: size.1), sources: .accessibility)
        }
        raw.append(Candidate(rect: CGRect(x: 150, y: -64, width: 1000, height: 728), sources: .window))
        raw.append(Candidate(rect: display, sources: .display))
        let pool = CandidatePool(raw, cursor: cursor, bounds: display)

        // From the button, the smallest candidate, whatever the starting
        // selection would be.
        var index = 0
        var steps = 0
        while index < pool.candidates.count - 1 {
            let next = pool.step(from: index, .larger)
            XCTAssertGreaterThan(next, index)
            index = next
            steps += 1
        }
        XCTAssertEqual(pool.candidates[index].sources, .display)
        XCTAssertTrue((4...8).contains(steps), "took \(steps) steps")
    }

    func testStepFromAnInvalidIndexFallsBackToTheInitialSelection() {
        let pool = CandidatePool([square(50, .accessibility), square(400, .window)], cursor: cursor)
        XCTAssertEqual(pool.step(from: 99, .larger), pool.initialIndex)
    }

    // MARK: Initial selection

    func testInitialSelectionPrefersTheCardOverTheButtonInsideIt() {
        let pool = CandidatePool([
            square(20, .accessibility),                 // a label inside the button
            square(60, .accessibility), square(61, .visual),   // the button, seen twice
            square(300, .accessibility), square(302, .visual), // a card, seen twice
            square(600, .window), square(600, .accessibility), // the window and its AX twin
            Candidate(rect: display, sources: .display),
        ], cursor: cursor, bounds: display)
        let initial = try! XCTUnwrap(pool.initialIndex)
        XCTAssertEqual(pool.candidates[initial].rect.width, 300)
        XCTAssertEqual(pool.candidates[initial].sources, [.accessibility, .visual])
    }

    func testWindowConfirmedByAccessibilityIsNotTheStartingPoint() {
        // Before the visual source exists every pool looks like this: the
        // window is the only rectangle two sources agree on.
        let pool = CandidatePool([
            square(40, .accessibility),
            square(200, .accessibility),
            square(600, .window), square(600, .accessibility),
            Candidate(rect: display, sources: .display),
        ], cursor: cursor, bounds: display)
        let initial = try! XCTUnwrap(pool.initialIndex)
        XCTAssertEqual(pool.candidates[initial].rect.width, 200)
    }

    func testInitialSelectionSkipsTheControlsOfARealElementChain() {
        // A chat message: text run, the message group, the list, the scroll
        // area and the split group around it, in a 1200x800 window.
        let window = CGRect(x: 100, y: 50, width: 1200, height: 800)
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 380, y: 292, width: 240, height: 17), sources: .accessibility, role: "AXStaticText"),
            Candidate(rect: CGRect(x: 360, y: 260, width: 640, height: 90), sources: .accessibility, role: "AXGroup"),
            Candidate(rect: CGRect(x: 340, y: 100, width: 940, height: 640), sources: .accessibility, role: "AXList"),
            Candidate(rect: CGRect(x: 340, y: 90, width: 950, height: 700), sources: .accessibility, role: "AXScrollArea"),
            Candidate(rect: CGRect(x: 100, y: 78, width: 1200, height: 772), sources: .accessibility, role: "AXSplitGroup"),
            Candidate(rect: window, sources: .window),
            Candidate(rect: display, sources: .display),
        ], cursor: cursor, bounds: display)
        let initial = try! XCTUnwrap(pool.initialIndex)
        XCTAssertEqual(pool.candidates[initial].role, "AXGroup")
    }

    func testInitialSelectionPrefersContentRolesOverControls() {
        // About the same size: the image is the thing to capture.
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 300, y: 250, width: 220, height: 110), sources: .accessibility, role: "AXButton"),
            Candidate(rect: CGRect(x: 290, y: 240, width: 240, height: 130), sources: .accessibility, role: "AXImage"),
            square(600, .window),
        ], cursor: cursor, bounds: display)
        XCTAssertEqual(pool.candidates[pool.initialIndex!].role, "AXImage")
    }

    func testInitialSelectionIsTheWindowWhenOnlyTinyControlsAreInside() {
        // A canvas app: the accessibility tree has nothing but a small icon.
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 390, y: 290, width: 32, height: 32), sources: .accessibility, role: "AXButton"),
            square(600, .window),
            Candidate(rect: display, sources: .display),
        ], cursor: cursor, bounds: display)
        XCTAssertTrue(pool.candidates[pool.initialIndex!].sources.contains(.window))
    }

    func testInitialSelectionAvoidsStripsAndNearWindowContainers() {
        let window = CGRect(x: 100, y: 0, width: 600, height: 600)
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 100, y: 285, width: 600, height: 30), sources: .accessibility, role: "AXToolbar"),
            Candidate(rect: CGRect(x: 250, y: 200, width: 300, height: 200), sources: .accessibility),
            Candidate(rect: CGRect(x: 102, y: 2, width: 596, height: 560), sources: .accessibility),
            Candidate(rect: window, sources: .window),
        ], cursor: cursor, bounds: display, rules: noMerge)
        XCTAssertEqual(pool.candidates[pool.initialIndex!].rect.size, CGSize(width: 300, height: 200))
    }

    func testMergingKeepsTheAccessibilityRole() {
        let pool = CandidatePool([
            Candidate(rect: CGRect(x: 300, y: 200, width: 200, height: 200), sources: .accessibility, role: "AXImage"),
            Candidate(rect: CGRect(x: 299, y: 199, width: 202, height: 202), sources: .visual),
        ], cursor: cursor)
        XCTAssertEqual(pool.candidates.count, 1)
        XCTAssertEqual(pool.candidates[0].role, "AXImage")
    }

    func testInitialSelectionFallsBackToVisualThenWindowThenDisplay() {
        let screen = Candidate(rect: display, sources: .display)

        let visualOnly = CandidatePool([square(80, .visual), square(600, .window), screen], cursor: cursor, bounds: display)
        XCTAssertEqual(visualOnly.candidates[visualOnly.initialIndex!].sources, .visual)

        let windowOnly = CandidatePool([square(600, .window), square(600, .accessibility), screen], cursor: cursor, bounds: display)
        XCTAssertTrue(windowOnly.candidates[windowOnly.initialIndex!].sources.contains(.window))

        let desktop = CandidatePool([screen], cursor: cursor, bounds: display)
        XCTAssertEqual(desktop.candidates[desktop.initialIndex!].sources, .display)
    }

    // MARK: Keeping the selection across rebuilds

    func testIndexMatchingFindsTheSameRectangleAfterARebuild() {
        let before = CandidatePool([square(50, .accessibility), square(300, .accessibility), square(600, .window)], cursor: cursor)
        let selected = before.candidates[1].rect
        // The visual source arrives and adds rectangles around it.
        let after = CandidatePool([
            square(50, .accessibility), square(100, .visual), square(301, .visual),
            square(300, .accessibility), square(600, .window),
        ], cursor: cursor)
        let index = try! XCTUnwrap(after.index(matching: selected))
        XCTAssertEqual(after.candidates[index].rect, selected)
        XCTAssertNil(after.index(matching: CGRect(x: 0, y: 0, width: 20, height: 20)))
    }

    // MARK: Codable

    func testCandidateRoundTripsThroughJSON() throws {
        let candidate = Candidate(rect: CGRect(x: 1.5, y: 2, width: 30, height: 40), sources: [.accessibility, .visual], label: "AXButton", role: "AXButton")
        let data = try JSONEncoder().encode(candidate)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["sources"] as? [String], ["accessibility", "visual"])
        XCTAssertEqual(json["width"] as? Double, 30)
        XCTAssertEqual(try JSONDecoder().decode(Candidate.self, from: data), candidate)
    }

    private var noMerge: PoolRules {
        var rules = PoolRules()
        rules.mergeIoU = 0.999
        return rules
    }
}
