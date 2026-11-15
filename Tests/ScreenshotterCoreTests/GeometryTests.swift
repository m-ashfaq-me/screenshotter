import CoreGraphics
import ScreenshotterCore
import XCTest

final class GeometryTests: XCTestCase {
    // A 1440x900 Retina primary display with a 1920x1080 non-Retina display to
    // its right, sitting 200 points higher.
    let primary = DisplayGeometry(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
    let secondary = DisplayGeometry(frame: CGRect(x: 1440, y: -200, width: 1920, height: 1080), scale: 1)

    func testAppKitAndGlobalPointsFlipAroundThePrimaryDisplay() {
        // The AppKit origin is the bottom-left corner of the primary display.
        XCTAssertEqual(Geometry.globalPoint(fromAppKit: CGPoint(x: 0, y: 0), primaryHeight: 900), CGPoint(x: 0, y: 900))
        XCTAssertEqual(Geometry.globalPoint(fromAppKit: CGPoint(x: 10, y: 890), primaryHeight: 900), CGPoint(x: 10, y: 10))
        // A point on the higher secondary display is above the AppKit top.
        XCTAssertEqual(Geometry.globalPoint(fromAppKit: CGPoint(x: 1500, y: 1000), primaryHeight: 900), CGPoint(x: 1500, y: -100))
        let p = CGPoint(x: 321.5, y: -44.25)
        XCTAssertEqual(Geometry.appKitPoint(fromGlobal: Geometry.globalPoint(fromAppKit: p, primaryHeight: 900), primaryHeight: 900), p)
    }

    func testAppKitRectUsesTheOppositeCorner() {
        // A 100x50 window whose top-left corner is 20 points from the top.
        let global = CGRect(x: 30, y: 20, width: 100, height: 50)
        let appKit = Geometry.appKitRect(fromGlobal: global, primaryHeight: 900)
        XCTAssertEqual(appKit, CGRect(x: 30, y: 830, width: 100, height: 50))
        XCTAssertEqual(Geometry.globalRect(fromAppKit: appKit, primaryHeight: 900), global)
    }

    func testSecondaryScreenFrameConvertsToGlobal() {
        // NSScreen.frame of the secondary display in AppKit coordinates.
        let appKitFrame = CGRect(x: 1440, y: 20, width: 1920, height: 1080)
        XCTAssertEqual(Geometry.globalRect(fromAppKit: appKitFrame, primaryHeight: 900), secondary.frame)
    }

    func testPixelRectOnRetinaDisplay() {
        let rect = CGRect(x: 100, y: 50, width: 200, height: 80)
        XCTAssertEqual(Geometry.pixelRect(fromGlobal: rect, in: primary), CGRect(x: 200, y: 100, width: 400, height: 160))
    }

    func testPixelRectOnOffsetNonRetinaDisplay() {
        let rect = CGRect(x: 1540, y: -100, width: 300, height: 200)
        XCTAssertEqual(Geometry.pixelRect(fromGlobal: rect, in: secondary), CGRect(x: 100, y: 100, width: 300, height: 200))
    }

    func testPixelRectRoundsEdgesAndClampsToTheDisplay() {
        let fractional = CGRect(x: 10.3, y: 10.6, width: 20.2, height: 20.2)
        // Edges at 20.6, 21.2, 61.0, 61.6 pixels round to 21, 21, 61, 62.
        XCTAssertEqual(Geometry.pixelRect(fromGlobal: fractional, in: primary), CGRect(x: 21, y: 21, width: 40, height: 41))

        let overflowing = CGRect(x: -50, y: 800, width: 200, height: 400)
        XCTAssertEqual(Geometry.pixelRect(fromGlobal: overflowing, in: primary), CGRect(x: 0, y: 1600, width: 300, height: 200))

        let outside = CGRect(x: 5000, y: 5000, width: 10, height: 10)
        XCTAssertEqual(Geometry.pixelRect(fromGlobal: outside, in: primary).width, 0)
    }

    func testAdjacentRectsShareAnEdgeInPixels() {
        let left = CGRect(x: 0, y: 0, width: 100.25, height: 10)
        let right = CGRect(x: 100.25, y: 0, width: 50, height: 10)
        XCTAssertEqual(
            Geometry.pixelRect(fromGlobal: left, in: primary).maxX,
            Geometry.pixelRect(fromGlobal: right, in: primary).minX
        )
    }

    func testPixelsRoundTripToGlobal() {
        let pixels = CGRect(x: 100, y: 100, width: 300, height: 200)
        let global = Geometry.globalRect(fromPixels: pixels, in: secondary)
        XCTAssertEqual(global, CGRect(x: 1540, y: -100, width: 300, height: 200))
        XCTAssertEqual(Geometry.pixelRect(fromGlobal: global, in: secondary), pixels)

        let retina = Geometry.globalRect(fromPixels: CGRect(x: 200, y: 100, width: 400, height: 160), in: primary)
        XCTAssertEqual(retina, CGRect(x: 100, y: 50, width: 200, height: 80))
    }

    func testPixelPointIsAlwaysAValidIndex() {
        XCTAssertTrue(Geometry.pixelPoint(fromGlobal: CGPoint(x: 10.5, y: 20.5), in: primary) == (21, 41))
        XCTAssertTrue(Geometry.pixelPoint(fromGlobal: CGPoint(x: 1440, y: 900), in: primary) == (2879, 1799))
        XCTAssertTrue(Geometry.pixelPoint(fromGlobal: CGPoint(x: -5, y: -5), in: primary) == (0, 0))
        XCTAssertTrue(Geometry.pixelPoint(fromGlobal: CGPoint(x: 1441, y: -199), in: secondary) == (1, 1))
    }

    func testLocalAndViewConversions() {
        let global = CGRect(x: 1500, y: -150, width: 100, height: 40)
        let local = Geometry.localRect(fromGlobal: global, in: secondary)
        XCTAssertEqual(local, CGRect(x: 60, y: 50, width: 100, height: 40))
        XCTAssertEqual(Geometry.globalRect(fromLocal: local, in: secondary), global)

        // In a view filling the display, the same rect measured from the bottom.
        XCTAssertEqual(Geometry.viewRect(fromLocal: local, viewHeight: 1080), CGRect(x: 60, y: 990, width: 100, height: 40))
        XCTAssertEqual(Geometry.localPoint(fromView: CGPoint(x: 60, y: 1030), viewHeight: 1080), CGPoint(x: 60, y: 50))
    }

    func testDisplayLookup() {
        let displays = [primary, secondary]
        XCTAssertEqual(Geometry.displayIndex(containing: CGPoint(x: 10, y: 10), in: displays), 0)
        XCTAssertEqual(Geometry.displayIndex(containing: CGPoint(x: 1500, y: -100), in: displays), 1)
        // Just past the bottom edge of the primary display: nearest wins.
        XCTAssertEqual(Geometry.displayIndex(containing: CGPoint(x: 700, y: 900), in: displays), 0)
        XCTAssertNil(Geometry.displayIndex(containing: .zero, in: []))
    }

    func testPixelSize() {
        XCTAssertEqual(primary.pixelWidth, 2880)
        XCTAssertEqual(primary.pixelHeight, 1800)
        XCTAssertEqual(secondary.pixelWidth, 1920)
    }
}
