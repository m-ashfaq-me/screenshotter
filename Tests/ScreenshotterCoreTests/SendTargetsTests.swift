import XCTest
@testable import ScreenshotterCore

final class SendTargetsTests: XCTestCase {
    private typealias App = SendTargets.RunningApp

    private let claude = App(bundleID: "com.anthropic.claudefordesktop", pid: 1)
    private let notes = App(bundleID: "com.apple.Notes", pid: 2)
    private let mail = App(bundleID: "com.apple.mail", pid: 3)
    private let finder = App(bundleID: "com.apple.finder", pid: 4)

    func testUnknownAppsAreLeftOut() {
        let result = SendTargets.rank(running: [finder, notes], recentPIDs: [4, 2], limit: 4)
        XCTAssertEqual(result, [2])
    }

    func testMostRecentlyUsedComesFirst() {
        let result = SendTargets.rank(running: [claude, notes, mail], recentPIDs: [3, 2], limit: 4)
        XCTAssertEqual(result, [3, 2, 1])
    }

    func testUnusedAppsFollowTheKnownOrder() {
        let result = SendTargets.rank(running: [notes, mail, claude], recentPIDs: [], limit: 4)
        XCTAssertEqual(result, [1, 3, 2])
    }

    func testLimitAndOneEntryPerApp() {
        let secondNotes = App(bundleID: "com.apple.Notes", pid: 9)
        let result = SendTargets.rank(running: [notes, secondNotes, mail, claude], recentPIDs: [9], limit: 2)
        XCTAssertEqual(result, [9, 1])
        XCTAssertEqual(SendTargets.rank(running: [notes], recentPIDs: [], limit: 0), [])
    }
}
