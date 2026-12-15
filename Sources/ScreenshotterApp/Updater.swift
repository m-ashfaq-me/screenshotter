import AppKit
import Sparkle

/// Self-updates through Sparkle. The app checks the feed named in its
/// Info.plist (SUFeedURL), and only installs an update signed with the
/// private key that matches SUPublicEDKey.
///
/// Sparkle asks on the second launch whether to check automatically, so
/// nothing is fetched before the user says yes. "Check for Updates…" in the
/// menu always works.
///
/// This is a menu bar app with no Dock icon, so a background check that
/// finds an update does not throw a window in front of whatever the user is
/// doing. It changes the menu item to "Update to 1.2…" and puts a dot on the
/// menu bar icon instead; Sparkle's own window comes up when the user picks
/// it. (Sparkle calls these "gentle reminders".)
@MainActor
final class Updater: NSObject, SPUStandardUserDriverDelegate {
    private var controller: SPUStandardUpdaterController?
    private var menuItem: NSMenuItem?
    /// Called with true when a background check found an update the user has
    /// not looked at yet, and with false once they have.
    var onReminderChanged: ((Bool) -> Void)?

    /// Starts the updater, but only in a build that names a feed and a key:
    /// not under `swift run`, and not in the sandbox (App Store) build,
    /// where the store does the updating.
    func start() {
        let info = Bundle.main.infoDictionary ?? [:]
        let feed = info["SUFeedURL"] as? String ?? ""
        let key = info["SUPublicEDKey"] as? String ?? ""
        guard !feed.isEmpty, !key.isEmpty else {
            Log.info("updates: off (no feed or key in Info.plist)")
            return
        }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        Log.info("updates: feed \(feed)")
    }

    /// "Check for Updates…", or nil when updates are off.
    func makeMenuItem() -> NSMenuItem? {
        guard let controller else { return nil }
        let item = NSMenuItem(title: Self.checkTitle, action: #selector(checkForUpdates), keyEquivalent: "")
        item.target = self
        menuItem = item
        _ = controller
        return item
    }

    private static let checkTitle = "Check for Updates…"

    @objc private func checkForUpdates() {
        // Sparkle's window belongs to this app, which is never in front on its own.
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }

    private func setReminder(_ version: String?) {
        menuItem?.title = version.map { "Update to \($0)…" } ?? Self.checkTitle
        onReminderChanged?(version != nil)
    }

    // MARK: SPUStandardUserDriverDelegate

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Sparkle may show its window right away only when the app has just
    /// been launched, which is when the user is paying attention to it.
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        let version = update.displayVersionString
        MainActor.assumeIsolated {
            if handleShowingUpdate {
                NSApp.activate(ignoringOtherApps: true)
            } else if !state.userInitiated {
                setReminder(version)
            }
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { setReminder(nil) }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { setReminder(nil) }
    }
}
