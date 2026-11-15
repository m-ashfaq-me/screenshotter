import AppKit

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

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }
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
            flash("Could not save")
        }
    }

    private func flash(_ message: String) {
        view?.showMessage(message)
        dismissTimer?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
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
    private let messageLabel = NSTextField(labelWithString: "")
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

        messageLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        messageLabel.textColor = .white
        messageLabel.alignment = .center
        messageLabel.drawsBackground = true
        messageLabel.backgroundColor = NSColor.black.withAlphaComponent(0.6)
        messageLabel.frame = bounds
        messageLabel.autoresizingMask = [.width, .height]
        messageLabel.isHidden = true
        messageLabel.cell?.usesSingleLineMode = true
        addSubview(messageLabel)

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

    func showMessage(_ text: String) {
        messageLabel.stringValue = text
        // Centre the single line vertically by padding the frame.
        let height: CGFloat = 20
        messageLabel.frame = NSRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
        messageLabel.isHidden = false
        buttonBar.isHidden = true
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
