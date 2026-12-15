import AppKit
import Carbon.HIToolbox
import ScreenshotterCore

/// Remembers the order in which the user has switched between apps, so the
/// one they were just in is offered first.
@MainActor
final class RecentApps {
    static let shared = RecentApps()

    /// Process IDs, newest first.
    private(set) var pids: [pid_t] = []
    private var observer: NSObjectProtocol?

    func start() {
        guard observer == nil else { return }
        if let front = NSWorkspace.shared.frontmostApplication { note(front) }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.note(app) }
        }
    }

    private func note(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid != ProcessInfo.processInfo.processIdentifier else { return }
        pids.removeAll { $0 == pid }
        pids.insert(pid, at: 0)
        if pids.count > 40 { pids.removeLast(pids.count - 40) }
    }
}

/// An open app the capture can be pasted into.
struct SendDestination {
    let app: NSRunningApplication
    let name: String
    let icon: NSImage

    /// The open apps worth offering, best first.
    @MainActor
    static func current(limit: Int = 4) -> [SendDestination] {
        let regular = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.bundleIdentifier != nil
        }
        let running = regular.map { SendTargets.RunningApp(bundleID: $0.bundleIdentifier ?? "", pid: $0.processIdentifier) }
        let ranked = SendTargets.rank(running: running, recentPIDs: RecentApps.shared.pids, limit: limit)
        return ranked.compactMap { pid in
            guard let app = regular.first(where: { $0.processIdentifier == pid }) else { return nil }
            let name = app.localizedName ?? app.bundleIdentifier ?? "App"
            let icon = app.icon ?? NSImage(systemSymbolName: "app", accessibilityDescription: name) ?? NSImage()
            return SendDestination(app: app, name: name, icon: icon)
        }
    }
}

/// Brings an app forward and pastes into it. It only ever pastes: sending
/// the message stays with the user.
@MainActor
enum PasteSender {
    /// Time for an app to take one picture off the clipboard before the next
    /// one replaces it.
    private static let pauseBetweenPastes: TimeInterval = 0.45

    /// Pastes once per entry in `clipboardLoads`, running each just before
    /// its ⌘V to put the next thing on the clipboard. `completion` gets the number of pastes posted. When it
    /// is short, the last thing loaded is still on the clipboard.
    static func send(to app: NSRunningApplication, clipboardLoads: [() -> Void], completion: @escaping (Int) -> Void) {
        guard let first = clipboardLoads.first else {
            completion(0)
            return
        }
        first()
        if let url = app.bundleURL {
            // Opening the app, unlike activating it, also brings back a
            // window when every one of them has been closed.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in }
        } else {
            app.activate()
        }
        waitUntilFrontmost(app, attemptsLeft: 30, clipboardLoads: clipboardLoads, completion: completion)
    }

    private static func waitUntilFrontmost(
        _ app: NSRunningApplication, attemptsLeft: Int, clipboardLoads: [() -> Void], completion: @escaping (Int) -> Void
    ) {
        let pid = app.processIdentifier
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            guard attemptsLeft > 0, !app.isTerminated else {
                Log.info("send: \(app.localizedName ?? "app") did not come forward")
                completion(0)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                waitUntilFrontmost(app, attemptsLeft: attemptsLeft - 1, clipboardLoads: clipboardLoads, completion: completion)
            }
            return
        }
        // A moment for the app to put keyboard focus back where it was.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  Permissions.hasAccessibility, focusCanTakePaste(pid: pid), postPaste()
            else {
                completion(0)
                return
            }
            pasteRemaining(Array(clipboardLoads.dropFirst()), into: pid, pasted: 1, completion: completion)
        }
    }

    private static func pasteRemaining(_ loads: [() -> Void], into pid: pid_t, pasted: Int, completion: @escaping (Int) -> Void) {
        guard let next = loads.first else {
            completion(pasted)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + pauseBetweenPastes) {
            // Stop if the user has switched away: the rest would land elsewhere.
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                completion(pasted)
                return
            }
            next()
            guard postPaste() else {
                completion(pasted)
                return
            }
            pasteRemaining(Array(loads.dropFirst()), into: pid, pasted: pasted + 1, completion: completion)
        }
    }

    /// Roles that certainly do nothing useful with a pasted picture. Anything
    /// else gets the paste, including apps that do not say what has focus
    /// (Electron apps often do not until asked).
    private static let nonTextRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem",
        "AXTable", "AXOutline", "AXList", "AXRow", "AXCell", "AXImage", "AXToolbar", "AXTabGroup",
        "AXSlider", "AXLink", "AXStaticText",
    ]

    private static func focusCanTakePaste(pid: pid_t) -> Bool {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return true }
        let element = value as! AXUIElement

        var range: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success {
            return true
        }
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
              let role = role as? String
        else { return true }
        if nonTextRoles.contains(role) {
            Log.info("send: focus is on \(role), not pasting")
            return false
        }
        return true
    }

    private static func postPaste() -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        let key = keyCode(producing: "v")
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// The key that types `character` on the current layout. Shortcuts are
    /// matched by character, so on Dvorak or AZERTY the V key is elsewhere.
    private static func keyCode(producing character: String) -> CGKeyCode {
        let ansiV = CGKeyCode(kVK_ANSI_V)
        guard character == "v",
              let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return ansiV }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes -> CGKeyCode in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return ansiV }
            for code in UInt16(0)..<127 {
                var deadKeys: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count, &length, &characters
                )
                if status == noErr, length == 1, String(utf16CodeUnits: characters, count: 1) == character {
                    return code
                }
            }
            return ansiV
        }
    }
}

/// The strip above the thumbnails: an x that hides the whole preview, then one
/// icon per open app the captures can be pasted into, then the system share
/// menu for everything else. With more
/// than one capture it starts by saying whether all of them are on the
/// clipboard (and copies them when they are not), then a count, since the
/// icons act on all of them.
final class SendBar: NSVisualEffectView, NSSharingServicePickerDelegate {
    var onSend: ((SendDestination) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    /// The share menu opened.
    var onShareBegan: (() -> Void)?
    /// The share menu closed; `shared` says whether a service was picked.
    var onShareEnded: ((_ shared: Bool) -> Void)?
    /// "Copy all" was pressed.
    var onCopyAll: (() -> Void)?
    /// The x was pressed: hide the whole preview.
    var onHide: (() -> Void)?

    private var copyButton: NSButton?
    private var allCopied = true

    private let destinations: [SendDestination]
    private let fileURLs: [URL]

    /// - Parameter allCopied: The clipboard holds every capture.
    init(destinations: [SendDestination], fileURLs: [URL], allCopied: Bool) {
        self.destinations = destinations
        self.fileURLs = fileURLs
        super.init(frame: .zero)

        let count = fileURLs.count
        let what = count == 1 ? "" : "\(count) captures "
        // The x comes first, kept apart from the icons by a divider, so it
        // reads as closing the whole preview rather than as one more place
        // to send to. The captures stay on the clipboard.
        let hideImage = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil) ?? NSImage()
        let hide = NSButton(image: hideImage, target: self, action: #selector(hidePressed))
        hide.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        hide.contentTintColor = NSColor.white.withAlphaComponent(0.85)
        style(hide, label: count == 1 ? "Hide preview (stays copied)" : "Hide all \(count) (they stay copied)")
        var buttons: [NSView] = [hide, Self.makeDivider()]
        let lead = buttons.count
        if count > 1 {
            let copy = NSButton(title: "", target: self, action: #selector(copyAllPressed))
            copy.isBordered = false
            copy.imagePosition = .imageLeading
            copy.imageHugsTitle = true
            copy.alignment = .left
            // Room for the longer of its two titles, so the strip never changes size.
            let widest = [Self.copyTitle(count: count, copied: true), Self.copyTitle(count: count, copied: false), Self.removedTitle(count: count)]
                .map { Self.stripTitle($0).size().width }.max() ?? 0
            copy.widthAnchor.constraint(equalToConstant: ceil(widest) + 22).isActive = true
            buttons.append(copy)
            copyButton = copy

            buttons.append(Self.makeDivider())

            let label = NSTextField(labelWithAttributedString: Self.stripTitle("Send all \(count)"))
            buttons.append(label)
        }
        for (index, destination) in destinations.enumerated() {
            let icon = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { rect in
                destination.icon.draw(in: rect)
                return true
            }
            let button = NSButton(image: icon, target: self, action: #selector(destinationPressed(_:)))
            button.tag = index
            style(button, label: "Paste \(what)into \(destination.name)")
            buttons.append(button)
        }
        let shareImage = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share") ?? NSImage()
        let share = NSButton(image: shareImage, target: self, action: #selector(sharePressed(_:)))
        share.contentTintColor = .white
        style(share, label: "Share…")
        buttons.append(share)

        let stack = NSStackView(views: buttons)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        // x | the rest: room either side of the divider.
        stack.setCustomSpacing(6, after: buttons[0])
        stack.setCustomSpacing(count > 1 ? 10 : 6, after: buttons[1])
        if count > 1 {
            // Clipboard status | "Send all N" then the icons: room either side
            // of the divider, and between the label and the first icon.
            stack.setCustomSpacing(8, after: buttons[lead])
            stack.setCustomSpacing(10, after: buttons[lead + 1])
            stack.setCustomSpacing(8, after: buttons[lead + 2])
        }

        // The blur alone is pale over a white page; this keeps the white and
        // green text readable on any background.
        let shade = NSView()
        shade.wantsLayer = true
        shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
        shade.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shade)

        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        appearance = NSAppearance(named: .vibrantDark)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        addSubview(stack)
        NSLayoutConstraint.activate([
            shade.leadingAnchor.constraint(equalTo: leadingAnchor),
            shade.trailingAnchor.constraint(equalTo: trailingAnchor),
            shade.topAnchor.constraint(equalTo: topAnchor),
            shade.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        setAccessibilityLabel("Send capture to")
        self.allCopied = !allCopied
        setAllCopied(allCopied)
    }

    private static func makeDivider() -> NSView {
        let divider = NSBox()
        divider.boxType = .custom
        divider.borderWidth = 0
        divider.fillColor = NSColor.white.withAlphaComponent(0.25)
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 16).isActive = true
        return divider
    }

    private static func stripTitle(_ text: String, color: NSColor = .white) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: color,
        ])
    }

    private static func copyTitle(count: Int, copied: Bool) -> String {
        copied ? "All \(count) copied" : "Copy all \(count)"
    }

    private static func removedTitle(count: Int) -> String {
        "Now \(count) copied"
    }

    private var flashGeneration = 0
    private var isFlashing = false

    /// A capture was removed and the clipboard now holds the ones left: says
    /// so for a moment, then goes back to the usual label.
    func flashRemoved() {
        guard let copyButton else { return }
        let title = Self.removedTitle(count: fileURLs.count)
        copyButton.attributedTitle = Self.stripTitle(title, color: .systemOrange)
        copyButton.image = NSImage(systemSymbolName: "minus.circle.fill", accessibilityDescription: nil)
        copyButton.contentTintColor = .systemOrange
        copyButton.setAccessibilityLabel(title)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: "Removed. \(fileURLs.count) captures on the clipboard",
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
        isFlashing = true
        flashGeneration += 1
        let generation = flashGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self, self.flashGeneration == generation else { return }
            self.isFlashing = false
            let copied = self.allCopied
            self.allCopied = !copied
            self.setAllCopied(copied)
        }
    }

    /// Says whether the clipboard holds every capture: a green "All 3 copied"
    /// when it does, an offer to "Copy all 3" when it does not.
    func setAllCopied(_ copied: Bool) {
        guard copied != allCopied, let copyButton else { return }
        allCopied = copied
        // The "removed" message keeps the label for a moment, unless the
        // clipboard has stopped holding the pile, which it must not hide.
        if isFlashing {
            guard !copied else { return }
            isFlashing = false
            flashGeneration += 1
        }
        let title = Self.copyTitle(count: fileURLs.count, copied: copied)
        copyButton.attributedTitle = Self.stripTitle(title, color: copied ? .systemGreen : .white)
        copyButton.image = NSImage(systemSymbolName: copied ? "checkmark.circle.fill" : "doc.on.doc", accessibilityDescription: nil)
        copyButton.contentTintColor = copied ? .systemGreen : .white
        copyButton.toolTip = copied
            ? "All \(fileURLs.count) captures are on the clipboard. Paste anywhere with ⌘V"
            : "Put all \(fileURLs.count) captures on the clipboard"
        copyButton.setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func style(_ button: NSButton, label: String) {
        button.isBordered = false
        button.imageScaling = .scaleProportionallyDown
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.widthAnchor.constraint(equalToConstant: 26).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }

    /// The pointer is over the strip right now.
    var containsPointer: Bool {
        guard let window else { return false }
        return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    @objc private func copyAllPressed() { onCopyAll?() }
    @objc private func hidePressed() { onHide?() }

    @objc private func destinationPressed(_ sender: NSButton) {
        guard destinations.indices.contains(sender.tag) else { return }
        onSend?(destinations[sender.tag])
    }

    @objc private func sharePressed(_ sender: NSButton) {
        let picker = NSSharingServicePicker(items: fileURLs)
        picker.delegate = self
        onShareBegan?()
        picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        onShareEnded?(service != nil)
    }
}
