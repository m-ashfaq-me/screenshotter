import AppKit
import QuartzCore

/// The floating thumbnail shown after a capture. Drag it into another app,
/// click it to open in Preview, or use the buttons that appear on hover. It
/// goes away by itself after a few seconds unless the pointer is over it.
@MainActor
final class PreviewController {
    private var panel: NSPanel?
    private var view: PreviewView?
    private var dismissTimer: Timer?
    private let settings: AppSettings

    static let maxSize = CGSize(width: 260, height: 170)
    static let minSize = CGSize(width: 150, height: 72)
    static let margin: CGFloat = 20

    init(settings: AppSettings) {
        self.settings = settings
    }

    func show(_ result: CaptureResult) {
        dismiss(animated: false)

        let fit = min(Self.maxSize.width / result.pointSize.width, Self.maxSize.height / result.pointSize.height, 1)
        let size = CGSize(
            width: max(Self.minSize.width, (result.pointSize.width * fit).rounded()),
            height: max(Self.minSize.height, (result.pointSize.height * fit).rounded())
        )
        let screen = result.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(
            x: visible.maxX - size.width - Self.margin, y: visible.minY + Self.margin,
            width: size.width, height: size.height
        )

        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = PreviewView(frame: NSRect(origin: .zero, size: size), result: result)
        view.onCopy = { [weak self] in
            CaptureWriter.copyToClipboard(result)
            self?.flash("Copied")
        }
        view.onSave = { [weak self] in self?.save(result) }
        view.onClose = { [weak self] in self?.dismiss(animated: true) }
        view.onOpen = { [weak self] in
            Self.openInPreview(result.fileURL)
            self?.dismiss(animated: true)
        }
        view.onDragEnded = { [weak self] dropped in
            if dropped { self?.dismiss(animated: true) } else { self?.scheduleDismiss() }
        }
        view.onHoverChanged = { [weak self] hovering in
            if hovering { self?.dismissTimer?.invalidate() } else { self?.scheduleDismiss() }
        }
        panel.contentView = view
        self.panel = panel
        self.view = view

        // Slides in from the screen edge, like the system screenshot thumbnail.
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduceMotion {
            var start = frame
            start.origin.x += 28
            panel.setFrame(start, display: false)
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.18 : 0.32
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            panel.animator().alphaValue = 1
            if !reduceMotion { panel.animator().setFrame(frame, display: true) }
        }
        // The capture is already on the clipboard at this point. Say so, then
        // get out of the way so the thumbnail is clean to look at and drag.
        view.showMessage("Copied", hideAfter: 1.8)
        scheduleDismiss()
    }

    /// Hides the thumbnail. Called with `animated: false` right before a new
    /// capture so it is not in the frozen frame.
    func dismiss(animated: Bool) {
        dismissTimer?.invalidate()
        dismissTimer = nil
        guard let panel else { return }
        self.panel = nil
        view = nil
        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.2
                panel.animator().alphaValue = 0
            }, completionHandler: {
                panel.orderOut(nil)
            })
        } else {
            panel.orderOut(nil)
        }
    }

    private func scheduleDismiss() {
        dismissTimer?.invalidate()
        guard panel != nil, view?.isHovering != true, view?.isDragging != true else { return }
        dismissTimer = Timer.scheduledTimer(withTimeInterval: max(1, settings.previewSeconds), repeats: false) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.view?.isHovering == true || self.view?.isDragging == true { return }
                self.dismiss(animated: true)
            }
        }
    }

    private func save(_ result: CaptureResult) {
        do {
            let url = try CaptureWriter.save(result, to: settings.saveFolder)
            Log.info("saved \(url.path)")
            flash("Saved to \(settings.saveFolder.lastPathComponent)")
        } catch {
            Log.info("save failed: \(error.localizedDescription)")
            flash("Could not save", failed: true)
        }
    }

    private func flash(_ message: String, failed: Bool = false) {
        if failed {
            view?.showMessage(message, symbol: "exclamationmark.triangle.fill", tint: .systemYellow)
        } else {
            view?.showMessage(message)
        }
        dismissTimer?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            self?.dismiss(animated: true)
        }
    }

    private static func openInPreview(_ url: URL) {
        if let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") {
            NSWorkspace.shared.open([url], withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}

/// The thumbnail itself: image, hover buttons, drag source.
final class PreviewView: NSView, NSDraggingSource {
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onClose: (() -> Void)?
    var onOpen: (() -> Void)?
    var onDragEnded: ((_ dropped: Bool) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    private(set) var isHovering = false
    private(set) var isDragging = false

    private let result: CaptureResult
    private let imageView = NSImageView()
    private let buttonBar = NSVisualEffectView()
    private let toast = NSVisualEffectView()
    private let toastIcon = NSImageView()
    private let toastLabel = NSTextField(labelWithString: "")
    private var toastGeneration = 0
    private var mouseDownLocation: CGPoint?

    init(frame: NSRect, result: CaptureResult) {
        self.result = result
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.55).cgColor
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        imageView.image = result.image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        imageView.unregisterDraggedTypes()
        addSubview(imageView)

        let buttons = NSStackView(views: [
            makeButton("doc.on.doc", "Copy", #selector(copyPressed)),
            makeButton("square.and.arrow.down", "Save", #selector(savePressed)),
            makeButton("xmark", "Close", #selector(closePressed)),
        ])
        buttons.orientation = .horizontal
        buttons.spacing = 2
        buttons.edgeInsets = NSEdgeInsets(top: 2, left: 5, bottom: 2, right: 5)
        buttons.translatesAutoresizingMaskIntoConstraints = false

        buttonBar.material = .hudWindow
        buttonBar.blendingMode = .withinWindow
        buttonBar.state = .active
        buttonBar.wantsLayer = true
        buttonBar.layer?.cornerRadius = 7
        buttonBar.layer?.masksToBounds = true
        buttonBar.translatesAutoresizingMaskIntoConstraints = false
        buttonBar.alphaValue = 0
        buttonBar.addSubview(buttons)
        addSubview(buttonBar)

        // Confirmation toast: a frosted capsule with a symbol and a word,
        // resting on the lower edge of the thumbnail.
        toastIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        toastIcon.translatesAutoresizingMaskIntoConstraints = false
        toastLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        toastLabel.textColor = .white
        toastLabel.lineBreakMode = .byTruncatingTail
        toastLabel.translatesAutoresizingMaskIntoConstraints = false

        let toastStack = NSStackView(views: [toastIcon, toastLabel])
        toastStack.orientation = .horizontal
        toastStack.spacing = 5
        toastStack.edgeInsets = NSEdgeInsets(top: 0, left: 9, bottom: 0, right: 11)
        toastStack.translatesAutoresizingMaskIntoConstraints = false

        toast.material = .hudWindow
        toast.blendingMode = .withinWindow
        toast.state = .active
        toast.wantsLayer = true
        toast.layer?.cornerRadius = 13
        toast.layer?.masksToBounds = true
        toast.translatesAutoresizingMaskIntoConstraints = false
        toast.alphaValue = 0
        toast.addSubview(toastStack)
        addSubview(toast)

        NSLayoutConstraint.activate([
            toastStack.leadingAnchor.constraint(equalTo: toast.leadingAnchor),
            toastStack.trailingAnchor.constraint(equalTo: toast.trailingAnchor),
            toastStack.topAnchor.constraint(equalTo: toast.topAnchor),
            toastStack.bottomAnchor.constraint(equalTo: toast.bottomAnchor),
            toast.heightAnchor.constraint(equalToConstant: 26),
            toast.centerXAnchor.constraint(equalTo: centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            toast.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -12),
        ])

        NSLayoutConstraint.activate([
            buttons.leadingAnchor.constraint(equalTo: buttonBar.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: buttonBar.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: buttonBar.topAnchor),
            buttons.bottomAnchor.constraint(equalTo: buttonBar.bottomAnchor),
            buttonBar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            buttonBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])

        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        toolTip = "Drag into an app, or click to open in Preview"
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func makeButton(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .white
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.widthAnchor.constraint(equalToConstant: 26).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    /// Shows the toast. With `hideAfter` it fades away by itself; without, it
    /// stays until the thumbnail is dismissed.
    func showMessage(
        _ text: String,
        symbol: String = "checkmark.circle.fill",
        tint: NSColor = .systemGreen,
        hideAfter: TimeInterval? = nil
    ) {
        toastLabel.stringValue = text
        toastIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        toastIcon.contentTintColor = tint
        toastGeneration += 1
        let generation = toastGeneration

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            toast.animator().alphaValue = 1
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = toast.layer {
            // Rises into place with a small settle.
            let rise = CASpringAnimation(keyPath: "transform.translation.y")
            rise.fromValue = -10
            rise.toValue = 0
            rise.mass = 1
            rise.stiffness = 380
            rise.damping = 24
            rise.duration = rise.settlingDuration
            layer.add(rise, forKey: "rise")
        }

        guard let hideAfter else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + hideAfter) { [weak self] in
            guard let self, self.toastGeneration == generation else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                self.toast.animator().alphaValue = 0
            }
        }
    }

    @objc private func copyPressed() { onCopy?() }
    @objc private func savePressed() { onSave?() }
    @objc private func closePressed() { onClose?() }

    // MARK: Hover

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        buttonBar.animator().alphaValue = 1
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        buttonBar.animator().alphaValue = 0
        onHoverChanged?(false)
    }

    // MARK: Click and drag

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation, !isDragging else { return }
        let now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) > 4 else { return }
        isDragging = true

        // A file for Finder, Mail and Slack; image data for apps that take
        // pictures straight from the pasteboard.
        let item = NSPasteboardItem()
        item.setString(result.fileURL.absoluteString, forType: .fileURL)
        item.setData(result.png, forType: .png)
        let dragItem = NSDraggingItem(pasteboardWriter: item)
        dragItem.setDraggingFrame(bounds, contents: result.image)
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownLocation = nil }
        guard mouseDownLocation != nil, !isDragging else { return }
        onOpen?()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        mouseDownLocation = nil
        onDragEnded?(operation != [])
    }
}
