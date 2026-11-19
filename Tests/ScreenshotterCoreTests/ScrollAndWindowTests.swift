import CoreGraphics
import ScreenshotterCore
import XCTest

final class ScrollStepperTests: XCTestCase {
    func testEachWheelNotchIsOneStep() {
        var stepper = ScrollStepper()
        XCTAssertEqual(stepper.feed(delta: 1, isPrecise: false), 1)
        XCTAssertEqual(stepper.feed(delta: -1, isPrecise: false), -1)
        // An accelerated notch is still one step.
        XCTAssertEqual(stepper.feed(delta: 9, isPrecise: false), 1)
    }

    func testFractionalWheelDeltasAccumulate() {
        var stepper = ScrollStepper()
        XCTAssertEqual(stepper.feed(delta: 0.4, isPrecise: false), 0)
        XCTAssertEqual(stepper.feed(delta: 0.4, isPrecise: false), 0)
        XCTAssertEqual(stepper.feed(delta: 0.4, isPrecise: false), 1)
        XCTAssertEqual(stepper.feed(delta: 0.4, isPrecise: false), 0)
    }

    func testTrackpadStepsOncePerThreshold() {
        var stepper = ScrollStepper()
        stepper.trackpadThreshold = 30
        var steps = 0
        steps += stepper.feed(delta: 4, isPrecise: true, gestureBegan: true)
        for _ in 0..<20 { steps += stepper.feed(delta: 4, isPrecise: true) }
        // 84 points of travel.
        XCTAssertEqual(steps, 2)
    }

    func testLaterStepsInOneGestureCanTakeMoreTravel() {
        var stepper = ScrollStepper()
        stepper.trackpadThreshold = 30
        stepper.trackpadRepeatThreshold = 60
        XCTAssertEqual(stepper.feed(delta: 30, isPrecise: true, gestureBegan: true), 1)
        XCTAssertEqual(stepper.feed(delta: 59, isPrecise: true), 0)
        XCTAssertEqual(stepper.feed(delta: 1, isPrecise: true), 1)
        // One big delta: 30 for the first step, then 60 each.
        XCTAssertEqual(stepper.feed(delta: 150, isPrecise: true, gestureBegan: true), 3)
        // Turning round is a first step again.
        XCTAssertEqual(stepper.feed(delta: -30, isPrecise: true), -1)
    }

    func testMomentumIsIgnored() {
        var stepper = ScrollStepper()
        stepper.trackpadThreshold = 30
        XCTAssertEqual(stepper.feed(delta: 31, isPrecise: true, gestureBegan: true), 1)
        var steps = 0
        for _ in 0..<50 { steps += stepper.feed(delta: 20, isPrecise: true, isMomentum: true) }
        XCTAssertEqual(steps, 0)
    }

    func testReversingDirectionDropsTheRemainder() {
        var stepper = ScrollStepper()
        stepper.trackpadThreshold = 30
        XCTAssertEqual(stepper.feed(delta: 25, isPrecise: true, gestureBegan: true), 0)
        XCTAssertEqual(stepper.feed(delta: -10, isPrecise: true), 0)
        XCTAssertEqual(stepper.feed(delta: -25, isPrecise: true), -1)
    }

    func testANewGestureStartsFromZero() {
        var stepper = ScrollStepper()
        stepper.trackpadThreshold = 30
        XCTAssertEqual(stepper.feed(delta: 29, isPrecise: true, gestureBegan: true), 0)
        XCTAssertEqual(stepper.feed(delta: 2, isPrecise: true, gestureBegan: true), 0)
    }

    func testZeroAndNonFiniteDeltasDoNothing() {
        var stepper = ScrollStepper()
        XCTAssertEqual(stepper.feed(delta: 0, isPrecise: false), 0)
        XCTAssertEqual(stepper.feed(delta: .nan, isPrecise: true), 0)
        XCTAssertEqual(stepper.feed(delta: 1, isPrecise: false), 1)
    }
}

final class WindowPickerTests: XCTestCase {
    let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let ourPID: Int32 = 999

    private func window(_ id: UInt32, pid: Int32 = 100, layer: Int = 0, alpha: Double = 1, _ bounds: CGRect) -> WindowRecord {
        WindowRecord(id: id, pid: pid, layer: layer, alpha: alpha, bounds: bounds, ownerName: "App \(pid)")
    }

    func testPicksTheFrontmostWindowUnderThePoint() {
        let records = [
            window(1, CGRect(x: 100, y: 100, width: 400, height: 300)),
            window(2, CGRect(x: 0, y: 0, width: 1000, height: 800)),
        ]
        XCTAssertEqual(WindowPicker.topmost(at: CGPoint(x: 200, y: 200), in: records, displays: [display])?.id, 1)
        XCTAssertEqual(WindowPicker.topmost(at: CGPoint(x: 50, y: 50), in: records, displays: [display])?.id, 2)
        XCTAssertNil(WindowPicker.topmost(at: CGPoint(x: 1200, y: 850), in: records, displays: [display]))
    }

    func testIgnoresOurOwnWindows() {
        let records = [
            window(1, pid: ourPID, layer: 1000, display),
            window(2, pid: ourPID, layer: 3, CGRect(x: 1100, y: 600, width: 300, height: 200)),
            window(3, CGRect(x: 0, y: 0, width: 1440, height: 900)),
        ]
        XCTAssertEqual(WindowPicker.topmost(at: CGPoint(x: 1200, y: 700), in: records, displays: [display], excluding: ourPID)?.id, 3)
    }

    func testIgnoresInvisibleAndTinyWindows() {
        let records = [
            window(1, alpha: 0, CGRect(x: 0, y: 0, width: 500, height: 500)),
            window(2, CGRect(x: 190, y: 190, width: 8, height: 30)),
            window(3, CGRect(x: 0, y: 0, width: 500, height: 500)),
        ]
        XCTAssertEqual(WindowPicker.topmost(at: CGPoint(x: 195, y: 200), in: records, displays: [display])?.id, 3)
    }

    func testIgnoresFullScreenHelperWindowsAboveTheNormalLayer() {
        let records = [
            window(1, layer: 20, display),   // the Dock's transparent full-screen window
            window(2, layer: 2147483630, CGRect(x: 0, y: 0, width: 40, height: 40)), // cursor level
            window(3, layer: -2147483603, display), // desktop icons
            window(4, CGRect(x: 0, y: 0, width: 1440, height: 900)),   // a real full-screen app
        ]
        XCTAssertEqual(WindowPicker.topmost(at: CGPoint(x: 20, y: 20), in: records, displays: [display])?.id, 4)
    }

    func testMenusAndTheMenuBarAreSelectable() {
        let records = [
            window(1, layer: 101, CGRect(x: 300, y: 24, width: 220, height: 400)),  // an open menu
            window(2, layer: 24, CGRect(x: 0, y: 0, width: 1440, height: 24)),      // the menu bar
            window(3, CGRect(x: 0, y: 24, width: 1440, height: 876)),
        ]
        XCTAssertEqual(WindowPicker.topmost(at: CGPoint(x: 350, y: 100), in: records, displays: [display])?.id, 1)
        XCTAssertEqual(WindowPicker.topmost(at: CGPoint(x: 700, y: 10), in: records, displays: [display])?.id, 2)
    }
}
