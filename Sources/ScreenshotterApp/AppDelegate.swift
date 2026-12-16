import AppKit
import Combine
import Quartz
import SwiftUI

/// The menu bar item and the glue between the pieces.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = AppSettings.shared
    private let hotkey = HotkeyManager()
    private let grabber = ScreenGrabber()
    private lazy var capture = CaptureController(grabber: grabber, settings: settings)
    private lazy var preview = PreviewController(settings: settings)
    private lazy var onboarding = OnboardingWindowController()
    private let updater = Updater()

    private var statusItem: NSStatusItem?
    private var captureItem: NSMenuItem?
    private var debugItem: NSMenuItem?
    private var settingsWindow: NSWindow?
    private var subscriptions = Set<AnyCancellable>()
    private var menuBarConfirmation = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        updater.start()
        buildMainMenu()
        buildStatusItem()

        capture.willBegin = { [weak self] in self?.preview.suspend() ?? false }
        capture.didEnd = { [weak self] in self?.preview.resume() }
        capture.onNeedsPermissions = { [weak self] in self?.onboarding.show() }
        capture.onCapture = { [weak self] region in self?.finish(region) }

        registerHotkey(settings.hotkey)
        settings.$hotkey.dropFirst().sink { [weak self] combo in
            self?.registerHotkey(combo)
        }.store(in: &subscriptions)

        NotificationCenter.default.addObserver(forName: .hotkeyRecordingChanged, object: nil, queue: .main) { [weak self] note in
            let recording = note.object as? Bool ?? false
            MainActor.assumeIsolated {
                guard let self else { return }
                if recording { self.hotkey.unregister() } else { self.registerHotkey(self.settings.hotkey) }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.grabber.invalidate() }
        }

        RecentApps.shared.start()
        CaptureWriter.removeOldTemporaryFiles()
        grabber.prefetch()

        // Grants are tied to the code signature and macOS can withdraw them,
        // so this is checked on every launch.
        let screen = Permissions.hasScreenRecording
        let accessibility = Permissions.hasAccessibility
        Log.info("ready. hotkey \(settings.hotkey.displayString), screen recording \(screen ? "granted" : "missing"), accessibility \(accessibility ? "granted" : "missing")")
        if !screen || !accessibility { onboarding.show() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Quick Look

    // The Quick Look panel looks for its controller along the responder
    // chain, which ends at the app delegate. See QuickLook.

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        QuickLook.shared.isOpen
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        QuickLook.shared.begin(panel)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        QuickLook.shared.end(panel)
    }

    // MARK: Hotkey

    private func registerHotkey(_ combo: HotkeyCombo) {
        let ok = hotkey.register(combo) { [weak self] in
            MainActor.assumeIsolated { self?.capture.toggle() }
        }
        captureItem?.title = ok ? "Capture Element" : "Capture Element (hotkey unavailable)"
        captureItem?.keyEquivalent = combo.menuKeyEquivalent
        captureItem?.keyEquivalentModifierMask = combo.cocoaModifiers
    }

    // MARK: After a capture

    private func finish(_ region: CapturedRegion) {
        let autoSave = settings.autoSave
        let folder = settings.saveFolder
        DispatchQueue.global(qos: .userInitiated).async {
            guard let result = CaptureWriter.makeResult(from: region) else {
                DispatchQueue.main.async { NSSound.beep() }
                return
            }
            if autoSave {
                do { try CaptureWriter.save(result, to: folder) } catch { Log.info("auto save failed: \(error.localizedDescription)") }
            }
            DispatchQueue.main.async {
                CaptureWriter.copyToClipboard(result)
                self.confirmInMenuBar()
                self.preview.show(result)
            }
        }
    }

    /// The menu bar icon turns into a checkmark for a moment: a confirmation
    /// that is visible even when the thumbnail is on another display.
    private func confirmInMenuBar() {
        guard let button = statusItem?.button else { return }
        let check = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
        check?.isTemplate = true
        button.image = check
        menuBarConfirmation += 1
        let confirmation = menuBarConfirmation
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self, self.menuBarConfirmation == confirmation else { return }
            let image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "Screenshotter")
            image?.isTemplate = true
            self.statusItem?.button?.image = image
        }
    }

    // MARK: Menus

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "Screenshotter")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "Screenshotter"

        let menu = NSMenu()
        menu.delegate = self
        let captureItem = NSMenuItem(title: "Capture Element", action: #selector(captureNow), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)
        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        let permissionsItem = NSMenuItem(title: "Permissions…", action: #selector(showPermissions), keyEquivalent: "")
        permissionsItem.target = self
        menu.addItem(permissionsItem)
        let debugItem = NSMenuItem(title: "Show All Candidates", action: #selector(toggleDebug), keyEquivalent: "")
        debugItem.target = self
        menu.addItem(debugItem)

        menu.addItem(.separator())
        if let updateItem = updater.makeMenuItem() {
            menu.addItem(updateItem)
        }
        menu.addItem(NSMenuItem(title: "Quit Screenshotter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu

        statusItem = item
        updater.onReminderChanged = { [weak self] waiting in self?.showUpdateDot(waiting) }
        self.captureItem = captureItem
        self.debugItem = debugItem
    }

    /// Puts a small blue dot on the menu bar icon while an update is
    /// waiting. The icon itself stays a template image, so it still follows
    /// a light or dark menu bar.
    private func showUpdateDot(_ show: Bool) {
        guard let button = statusItem?.button else { return }
        let identifier = NSUserInterfaceItemIdentifier("updateDot")
        button.subviews.first { $0.identifier == identifier }?.removeFromSuperview()
        button.toolTip = show ? "Screenshotter: an update is ready" : "Screenshotter"
        guard show else { return }
        let size: CGFloat = 6
        let dot = NSView(frame: NSRect(x: button.bounds.maxX - size - 2, y: 3, width: size, height: size))
        dot.identifier = identifier
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemBlue.cgColor
        dot.layer?.cornerRadius = size / 2
        // The button's coordinates are flipped: y counts from the top.
        dot.autoresizingMask = [.minXMargin, .maxYMargin]
        button.addSubview(dot)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        debugItem?.state = settings.showDebugCandidates ? .on : .off
    }

    /// An accessory app has no menu bar of its own, but text fields and
    /// windows still need the standard key equivalents to exist somewhere.
    private func buildMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Quit Screenshotter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        NSApp.mainMenu = main
    }

    @objc private func captureNow() {
        // Let the menu finish closing so it is not in the frozen frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.capture.toggle()
        }
    }

    @objc private func showPermissions() {
        onboarding.show()
    }

    @objc private func toggleDebug() {
        settings.showDebugCandidates.toggle()
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: SettingsView(settings: settings))
            let window = NSWindow(contentViewController: controller)
            window.title = "Screenshotter Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
