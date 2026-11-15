import AppKit
import ApplicationServices
import CoreGraphics

/// The two grants the app needs. Both are tied to the app's code signature, so
/// they are checked on every launch and before every capture, not only on
/// first run (plan, traps 3 and 7).
enum Permissions {
    /// Needed to capture the screen. Without it there is nothing to show.
    static var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }

    /// Needed to read other apps' elements. Without it the app still works
    /// with windows and the visual source.
    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    static var allGranted: Bool { hasScreenRecording && hasAccessibility }

    /// Shows the system prompt the first time and adds the app to the list in
    /// System Settings.
    static func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
    }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openScreenRecordingSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private static func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

/// A small window that says what is missing and links to the right panes.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var timer: Timer?
    private var screenRow: PermissionRow?
    private var accessibilityRow: PermissionRow?
    private var footer: NSTextField?

    func show() {
        if window == nil { build() }
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    /// The window, built and filled in but not shown. For `--render-ui`.
    func windowForSnapshot() -> NSWindow? {
        if window == nil { build() }
        refresh()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }

    private func build() {
        let title = NSTextField(labelWithString: "Screenshotter needs two permissions")
        title.font = .systemFont(ofSize: 17, weight: .semibold)

        let intro = NSTextField(wrappingLabelWithString:
            "macOS asks you to allow each one in System Settings. Nothing leaves this Mac: the app has no network code.")
        intro.textColor = .secondaryLabelColor

        let screenRow = PermissionRow(
            title: "Screen Recording",
            detail: "Required. Used to freeze the screen while you pick an element, and to crop the capture.",
            action: {
                Permissions.requestScreenRecording()
                Permissions.openScreenRecordingSettings()
            }
        )
        let accessibilityRow = PermissionRow(
            title: "Accessibility",
            detail: "Recommended. Used to read the outlines of buttons, fields and panels in other apps. Without it, selection falls back to windows and what can be seen in the pixels.",
            action: {
                Permissions.requestAccessibility()
                Permissions.openAccessibilitySettings()
            }
        )
        self.screenRow = screenRow
        self.accessibilityRow = accessibilityRow

        let footer = NSTextField(wrappingLabelWithString: "")
        footer.textColor = .secondaryLabelColor
        footer.font = .systemFont(ofSize: 11)
        self.footer = footer

        let relaunch = NSButton(title: "Relaunch", target: self, action: #selector(relaunch))
        let done = NSButton(title: "Done", target: self, action: #selector(close))
        done.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, relaunch, done])
        buttons.orientation = .horizontal
        relaunch.isHidden = Bundle.main.bundleURL.pathExtension != "app"

        let stack = NSStackView(views: [title, intro, screenRow, accessibilityRow, footer, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 480),
            screenRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48),
            accessibilityRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48),
            intro.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48),
        ])

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.title = "Screenshotter"
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(content.fittingSize)
        self.window = window
    }

    private func refresh() {
        let screen = Permissions.hasScreenRecording
        let accessibility = Permissions.hasAccessibility
        screenRow?.setGranted(screen)
        accessibilityRow?.setGranted(accessibility)
        if screen && accessibility {
            footer?.stringValue = "All set. Press the hotkey to capture."
        } else if !screen {
            footer?.stringValue = "After turning on Screen Recording, macOS only applies it once the app has been relaunched."
        } else {
            footer?.stringValue = "Screenshotter works now. Accessibility makes element selection more precise."
        }
    }

    @objc private func close() {
        window?.close()
    }

    @objc private func relaunch() {
        let url = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

/// One permission: a status dot, a name, an explanation and a button.
private final class PermissionRow: NSView {
    private let dot = NSImageView()
    private let button: NSButton
    private let action: () -> Void

    init(title: String, detail: String, action: @escaping () -> Void) {
        self.action = action
        button = NSButton(title: "Open Settings…", target: nil, action: nil)
        super.init(frame: .zero)
        button.target = self
        button.action = #selector(pressed)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        let detailLabel = NSTextField(wrappingLabelWithString: detail)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let text = NSStackView(views: [titleLabel, detailLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3

        dot.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [dot, text, button])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setGranted(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setGranted(_ granted: Bool) {
        let name = granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        dot.image = NSImage(systemSymbolName: name, accessibilityDescription: granted ? "Granted" : "Not granted")
        dot.contentTintColor = granted ? .systemGreen : .systemOrange
        button.isHidden = granted
    }

    @objc private func pressed() { action() }
}
