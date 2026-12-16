import AppKit
import Quartz

/// Shows captures in the system Quick Look panel, the same one Finder opens
/// with the space bar: large, with arrow keys between captures and its own
/// full screen button.
///
/// The panel only talks to an object it finds in the responder chain. This
/// app has no window of its own to put one in, so the app delegate takes
/// that role and hands the work on to here.
@MainActor
final class QuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLook()

    /// The panel is up with our captures in it. The app delegate offers to
    /// control the panel only while this is true.
    private(set) var isOpen = false
    private var urls: [URL] = []
    private var onClosed: (() -> Void)?
    /// The app that was in front before the panel opened. It gets the focus
    /// back when the panel closes, so looking at a capture does not leave
    /// you somewhere else.
    private var returnTo: NSRunningApplication?
    /// The screen the panel is kept centered on while it is open.
    private var screen: NSScreen?
    /// The panel was dragged by hand, so it stays where it was put until it
    /// next opens.
    private var movedByHand = false
    private var observers: [NSObjectProtocol] = []

    /// Opens the panel on `urls[index]`. While it is open the arrow keys move
    /// through all of `urls`. `onClosed` runs once the panel goes away.
    func show(_ urls: [URL], at index: Int, onClosed: @escaping () -> Void) {
        guard urls.indices.contains(index), let panel = QLPreviewPanel.shared() else { return }
        if !isOpen {
            let front = NSWorkspace.shared.frontmostApplication
            returnTo = front == NSRunningApplication.current ? nil : front
        }
        self.urls = urls
        self.onClosed = onClosed
        isOpen = true
        // Quick Look's panel takes keys (space and Escape close it) only
        // when the app is active.
        NSApp.activate(ignoringOtherApps: true)
        if panel.isVisible, panel.dataSource === self {
            panel.reloadData()
        } else {
            panel.updateController()
        }
        let wasOpen = panel.isVisible
        panel.makeKeyAndOrderFront(nil)
        panel.currentPreviewItemIndex = index
        if !wasOpen {
            // The screen the thumbnail was clicked on.
            let mouse = NSEvent.mouseLocation
            screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
            movedByHand = false
            watch(panel)
        }
        center(panel)
        // Quick Look settles its size a moment after it opens.
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel else { return }
            self.center(panel)
        }
    }

    // MARK: Placement

    /// Puts the panel in the middle of its screen. Quick Look otherwise opens
    /// it where it last was, and it changes size for every capture shown.
    private func center(_ panel: NSPanel) {
        guard isOpen, !movedByHand, !panel.styleMask.contains(.fullScreen) else { return }
        guard let visible = (screen ?? panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        var frame = panel.frame
        frame.size.width = min(frame.width, visible.width)
        frame.size.height = min(frame.height, visible.height)
        frame.origin.x = (visible.midX - frame.width / 2).rounded()
        frame.origin.y = (visible.midY - frame.height / 2).rounded()
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
    }

    /// Keeps the panel centered as Quick Look resizes it for each capture,
    /// until it is dragged by hand.
    private func watch(_ panel: NSPanel) {
        stopWatching()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel else { return }
                // Resized by hand, from an edge: leave it where the user has it.
                if NSEvent.pressedMouseButtons & 1 != 0 {
                    self.movedByHand = true
                    return
                }
                self.center(panel)
            }
        })
        observers.append(center.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // A move with the mouse button down is the user dragging it.
                if NSEvent.pressedMouseButtons & 1 != 0 { self?.movedByHand = true }
            }
        })
    }

    private func stopWatching() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    // MARK: Panel control, by way of the app delegate

    func begin(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
    }

    func end(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
        panel.delegate = nil
        isOpen = false
        urls = []
        stopWatching()
        screen = nil
        let closed = onClosed
        onClosed = nil
        // Only if we still have the focus: a click into another app also
        // closes the panel, and that app should keep it.
        if NSApp.isActive, let app = returnTo, !app.isTerminated { app.activate() }
        returnTo = nil
        closed?()
    }

    // MARK: QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated {
            urls.indices.contains(index) ? urls[index] as NSURL : nil
        }
    }
}
