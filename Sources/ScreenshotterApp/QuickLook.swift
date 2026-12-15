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
        panel.makeKeyAndOrderFront(nil)
        panel.currentPreviewItemIndex = index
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
