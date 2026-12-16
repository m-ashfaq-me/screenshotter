import AppKit
import QuartzCore

/// The floating thumbnail shown after a capture. Drag it into another app,
/// click it to open in Preview, use the buttons that appear on hover (the eye
/// opens it in Quick Look, as the space bar does in Finder), or pick
/// an open app from the strip above it to paste the capture there. The x at
/// the strip's left end hides it all at once, leaving the capture copied. It
/// goes away by itself after a few seconds unless the pointer is over it.
///
/// A capture taken while the thumbnail is still up joins it: the thumbnails
/// pile up, newest on top, all of them go onto the clipboard together, and
/// the strip sends the whole pile. Pointing at the pile opens it out into a
/// row where each capture can be looked at and removed; it closes again when
/// the pointer leaves.
@MainActor
final class PreviewController {
    private var panel: NSPanel?
    private var views: [PreviewView] = []
    /// The captures on show, oldest first.
    private var results: [CaptureResult] = []
    /// A capture is in progress and the pile is hidden to stay out of the frozen frame.
    private var suspended = false
    /// The pile is opened out into a row, so every capture can be reached.
    private var spreadOut = false
    private var sendBar: SendBar?
    /// The clipboard's change count right after the pile was written to it.
    /// While it still matches, the clipboard holds every capture in the pile.
    private var pileChangeCount: Int?
    /// Runs while there is a pile. Watches for the clipboard changing under
    /// it, so the strip's "copied" label never claims more than is true, and
    /// for the pointer leaving an opened-out pile.
    private var pileTimer: Timer?
    /// Counts layout changes, so a move that finishes after a newer one has
    /// started leaves the panel alone.
    private var layoutGeneration = 0
    private var dismissTimer: Timer?
    /// A capture is open in Quick Look, so the thumbnails stay up.
    private var quickLooking = false
    /// After Quick Look closes the row stays open until this time, even with
    /// the pointer away, so the captures are still laid out to pick the next.
    private var keepSpreadUntil: Date?
    /// How long that is.
    static let spreadAfterQuickLook: TimeInterval = 3
    private let settings: AppSettings
    /// The pointer is over the send strip, or its share menu is open.
    private var sendBarBusy = false

    static let maxSize = CGSize(width: 260, height: 170)
    /// Wide enough for the hover buttons and a short confirmation.
    static let minSize = CGSize(width: 136, height: 72)
    /// How far each older thumbnail peeks out, up and to the left, from
    /// under the one above it, and how many are allowed to peek.
    static let pileOffset: CGFloat = 9
    static let pileDepth = 4
    static let rowGap: CGFloat = 8
    static let margin: CGFloat = 20
    static let sendBarGap: CGFloat = 8

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// Adds a capture to the pile, or starts a new pile if none is up.
    func show(_ result: CaptureResult) {
        suspended = false
        results.append(result)
        rebuild(arriving: true)
        // The capture is already on the clipboard at this point; with a pile,
        // the whole pile replaces it, so one paste gives all of them. Say so,
        // then get out of the way so the thumbnail is clean to look at and drag.
        if results.count > 1 {
            copyPile()
            views.last?.showMessage("All \(results.count) copied", hideAfter: 1.8)
        } else {
            views.last?.showMessage("Copied", hideAfter: 1.8)
        }
    }

    /// A capture is starting: hides the pile so it is not in the frozen frame,
    /// but keeps its captures so the next one can join them. Returns true when
    /// it was on screen.
    @discardableResult
    func suspend() -> Bool {
        guard panel != nil else { return false }
        spreadOut = false
        suspended = true
        removePanel(animated: false)
        return true
    }

    /// The capture ended. Brings the hidden pile back; a new capture, if there
    /// is one, joins it a moment later.
    func resume() {
        guard suspended else { return }
        suspended = false
        if !results.isEmpty { rebuild(arriving: false) }
    }

    /// Hides the thumbnails and forgets their captures.
    func dismiss(animated: Bool) {
        results.removeAll()
        keepSpreadUntil = nil
        spreadOut = false
        suspended = false
        pileChangeCount = nil
        removePanel(animated: animated)
    }

    private func stopTimers() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        pileTimer?.invalidate()
        pileTimer = nil
    }

    private func removePanel(animated: Bool) {
        stopTimers()
        guard let panel else { return }
        self.panel = nil
        views = []
        sendBar = nil
        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.2
                panel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated { Self.retire(panel) }
            })
        } else {
            Self.retire(panel)
        }
    }

    /// Takes a panel off screen for good. Hiding one while its slide in is
    /// still running (a strip app clicked, or a new capture started, the
    /// moment it appears) can leave the window server showing it half faded,
    /// with nothing left here that would ever remove it. Closing the window,
    /// not just hiding it, tears that down; a panel is never shown again once
    /// it is retired. A second pass, after any animation has surely ended,
    /// catches one that came back anyway.
    private static func retire(_ panel: NSPanel) {
        panel.orderOut(nil)
        panel.close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            panel.alphaValue = 0
            panel.orderOut(nil)
            panel.close()
        }
    }

    // MARK: Layout

    /// Puts every capture in the pile on the clipboard as one entry.
    private func copyPile() {
        CaptureWriter.copyToClipboard(results)
        pileChangeCount = NSPasteboard.general.changeCount
        sendBar?.setAllCopied(true)
    }

    /// Nothing has been copied since the pile was put on the clipboard.
    private var pileIsOnClipboard: Bool {
        pileChangeCount == NSPasteboard.general.changeCount
    }

    private func thumbnailSize(for result: CaptureResult) -> CGSize {
        let largest = Self.maxSize
        let smallest = Self.minSize
        let fit = min(largest.width / result.pointSize.width, largest.height / result.pointSize.height, 1)
        return CGSize(
            width: max(smallest.width, (result.pointSize.width * fit).rounded()),
            height: max(smallest.height, (result.pointSize.height * fit).rounded())
        )
    }

    /// Builds the panel for the current captures. `arriving` is true when the
    /// last capture is new, which gets the slide in from the screen edge.
    private func rebuild(arriving: Bool) {
        layoutGeneration += 1
        let generation = layoutGeneration
        // A change of layout (the pile opening out or closing up, a capture
        // removed) keeps the panel and moves each thumbnail, and the strip,
        // from where it is on screen now to its new place. A new capture
        // starts afresh.
        let previous = arriving ? nil : panel
        var startFrames: [URL: NSRect] = [:]
        var startBarFrame: NSRect?
        if let previous {
            for view in views { startFrames[view.fileURL] = Self.screenFrame(of: view, in: previous) }
            if let sendBar { startBarFrame = Self.screenFrame(of: sendBar, in: previous) }
            stopTimers()
            views = []
            self.sendBar = nil
        } else {
            removePanel(animated: false)
        }
        guard let newest = results.last else {
            removePanel(animated: false)
            return
        }
        let results = results
        let stacked = results.count > 1

        let screen = newest.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let inRow = spreadOut && stacked
        // The same size in the pile and in the row, so the newest one stays
        // put under the pointer when the pile opens out.
        let sizes = results.map { thumbnailSize(for: $0) }

        // Where each thumbnail goes, measured from the bottom right corner.
        var insets: [CGPoint] = []
        if inRow {
            // A row, newest on the right. When it would be wider than the
            // screen the gap goes negative and older ones tuck under newer.
            let available = visible.width - 2 * Self.margin
            let thumbnailsWidth = sizes.reduce(0) { $0 + $1.width }
            var gap = Self.rowGap
            if thumbnailsWidth + gap * CGFloat(sizes.count - 1) > available {
                gap = ((available - thumbnailsWidth) / CGFloat(sizes.count - 1)).rounded(.down)
            }
            var right: CGFloat = 0
            for size in sizes.reversed() {
                insets.insert(CGPoint(x: right, y: 0), at: 0)
                right += size.width + gap
            }
        } else {
            // A pile: the newest sits in the corner, each older one is a step
            // up and to the left behind it. Past a few steps they stop spreading.
            insets = results.indices.map { index in
                let offset = CGFloat(min(results.count - 1 - index, Self.pileDepth)) * Self.pileOffset
                return CGPoint(x: offset, y: offset)
            }
        }
        let rowWidth = zip(sizes, insets).map { $0.width + $1.x }.max() ?? 0
        let rowHeight = zip(sizes, insets).map { $0.height + $1.y }.max() ?? 0

        let sendBar = SendBar(destinations: SendDestination.current(), fileURLs: results.map(\.fileURL), allCopied: pileIsOnClipboard)
        let barSize = sendBar.fittingSize
        let width = max(rowWidth, barSize.width)
        let frame = NSRect(
            x: visible.maxX - width - Self.margin, y: visible.minY + Self.margin,
            width: width, height: rowHeight + Self.sendBarGap + barSize.height
        )

        let panel = previous ?? NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        container.wantsLayer = true
        // Everything keeps its distance from the bottom right corner, which
        // is where the panel is anchored, so the panel can grow and shrink
        // around a move without anything jumping.
        container.autoresizingMask = [.width, .height]
        var views: [PreviewView] = []
        for (index, result) in results.enumerated() {
            let size = sizes[index]
            let inset = insets[index]
            let view = PreviewView(frame: NSRect(x: width - size.width - inset.x, y: inset.y, width: size.width, height: size.height), result: result)
            // In a pile only the top takes the pointer; closing it brings up the next.
            view.isCovered = !inRow && index < results.count - 1
            view.onCopy = { [weak self, weak view] in
                CaptureWriter.copyToClipboard(result)
                self?.flash("Copied", on: view, for: result)
            }
            view.onSave = { [weak self, weak view] in self?.save(result, from: view) }
            view.onQuickLook = { [weak self] in self?.quickLook(result) }
            view.onClose = { [weak self] in self?.remove(result, recopy: true) }
            view.onOpen = { [weak self] in
                Self.openInPreview(result.fileURL)
                self?.remove(result)
            }
            view.onDragEnded = { [weak self] dropped in
                if dropped { self?.remove(result) } else { self?.scheduleDismiss() }
            }
            view.onHoverChanged = { [weak self] hovering in
                if hovering { self?.dismissTimer?.invalidate() } else { self?.scheduleDismiss() }
                // Pointing at the pile opens it out. Not from inside the
                // event: the view that sent it is about to be replaced.
                if hovering { DispatchQueue.main.async { self?.spread() } }
            }
            view.removeToolTip = stacked ? "Remove from the pile and the clipboard" : "Remove"
            view.autoresizingMask = [.minXMargin, .maxYMargin]
            container.addSubview(view)
            views.append(view)
        }

        sendBar.frame = NSRect(x: width - barSize.width, y: rowHeight + Self.sendBarGap, width: barSize.width, height: barSize.height)
        sendBar.onSend = { [weak self] destination in self?.send(results, to: destination) }
        sendBar.onCopyAll = { [weak self] in self?.copyPile() }
        // Only the thumbnails go; the captures stay on the clipboard and on disk.
        sendBar.onHide = { [weak self] in self?.dismiss(animated: true) }
        sendBar.onHoverChanged = { [weak self] hovering in
            self?.sendBarBusy = hovering
            if hovering { self?.dismissTimer?.invalidate() } else { self?.scheduleDismiss() }
        }
        sendBar.onShareBegan = { [weak self] in
            self?.sendBarBusy = true
            self?.dismissTimer?.invalidate()
        }
        sendBar.onShareEnded = { [weak self] shared in
            self?.sendBarBusy = false
            if shared { self?.dismiss(animated: true) } else { self?.scheduleDismiss() }
        }
        sendBar.autoresizingMask = [.minXMargin, .maxYMargin]
        container.addSubview(sendBar)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let previous, !reduceMotion {
            // While things move the panel covers both the old and the new
            // layout; it takes its final size once they have arrived.
            let stage = previous.frame.union(frame)
            previous.disableScreenUpdatesUntilFlush()
            previous.setFrame(stage, display: false)
            previous.contentView = container
            var moves: [(NSView, NSRect)] = []
            for view in views {
                let target = view.frame
                if let start = startFrames[view.fileURL] {
                    view.frame = start.offsetBy(dx: -stage.minX, dy: -stage.minY)
                    moves.append((view, target))
                }
            }
            if let start = startBarFrame {
                let target = sendBar.frame
                sendBar.frame = start.offsetBy(dx: -stage.minX, dy: -stage.minY)
                moves.append((sendBar, target))
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.34
                context.allowsImplicitAnimation = true
                // Quick to start, long soft landing: reads as a glide rather than a jump.
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
                for (view, target) in moves { view.animator().frame = target }
            }, completionHandler: { [weak self, weak previous] in
                MainActor.assumeIsolated {
                    guard let self, let previous, self.panel === previous, self.layoutGeneration == generation else { return }
                    previous.setFrame(frame, display: true)
                    previous.invalidateShadow()
                }
            })
        } else if let previous {
            previous.setFrame(frame, display: false)
            previous.contentView = container
        } else {
            panel.contentView = container
        }
        self.panel = panel
        self.views = views
        self.sendBar = sendBar
        sendBarBusy = false
        if stacked {
            pileTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.sendBar?.setAllCopied(self.pileIsOnClipboard)
                    self.gatherIfPointerLeft()
                }
            }
        }

        // The first thumbnail slides in from the screen edge, like the system
        // screenshot thumbnail, and a new one on a pile fades in. A pile that
        // is only being rearranged changes in place.
        let slides = arriving && !stacked && !reduceMotion
        if slides {
            var start = frame
            start.origin.x += 28
            panel.setFrame(start, display: false)
        }
        panel.alphaValue = arriving ? 0 : 1
        panel.orderFrontRegardless()
        if arriving {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = slides ? 0.32 : 0.18
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
                panel.animator().alphaValue = 1
                if slides { panel.animator().setFrame(frame, display: true) }
            }
        }
        // The new views get no "entered" event for a pointer already over them.
        for view in views { view.syncHover() }
        sendBarBusy = sendBar.containsPointer
        scheduleDismiss()
    }

    /// Opens the pile out into a row.
    private func spread() {
        guard panel != nil, results.count > 1, !spreadOut else { return }
        spreadOut = true
        rebuild(arriving: false)
    }

    /// Closes the row back into a pile once the pointer is away from it. Not
    /// during a drag, with the share menu open or with Quick Look up: all of
    /// them belong to its views.
    private func gatherIfPointerLeft() {
        guard spreadOut, let panel, !sendBarBusy, !quickLooking, !views.contains(where: \.isDragging) else { return }
        if let until = keepSpreadUntil {
            guard Date() >= until else { return }
            keepSpreadUntil = nil
        }
        guard !panel.frame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) else { return }
        spreadOut = false
        rebuild(arriving: false)
    }

    /// Takes one capture out of the pile. With `recopy`, the clipboard is
    /// brought in line with what is left.
    private func remove(_ result: CaptureResult, recopy: Bool = false) {
        // A clipboard that held the pile keeps holding it, minus this one.
        let recopy = recopy || (results.count > 1 && pileIsOnClipboard)
        results.removeAll { $0.fileURL == result.fileURL }
        guard !results.isEmpty else {
            dismiss(animated: true)
            return
        }
        if results.count < 2 { spreadOut = false }
        if recopy { copyPile() }
        rebuild(arriving: false)
        // Removing a capture also took it off the clipboard. Say so.
        guard recopy else { return }
        if results.count > 1 {
            sendBar?.flashRemoved()
        } else {
            views.last?.showMessage("1 copied", hideAfter: 1.6)
        }
    }

    // MARK: Timing

    private var isBusy: Bool {
        sendBarBusy || quickLooking || views.contains { $0.isHovering || $0.isDragging }
    }

    private func scheduleDismiss() {
        dismissTimer?.invalidate()
        guard panel != nil, !isBusy else { return }
        dismissTimer = Timer.scheduledTimer(withTimeInterval: max(1, settings.previewSeconds), repeats: false) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.isBusy { return }
                self.dismiss(animated: true)
            }
        }
    }

    // MARK: Actions

    /// Puts the captures on the clipboard together (something else may have
    /// been copied since), brings the app forward and pastes once. Never
    /// presses Return.
    private func send(_ results: [CaptureResult], to destination: SendDestination) {
        dismiss(animated: true)
        let screen = results.last?.screen
        let total = results.count
        PasteSender.send(to: destination.app, clipboardLoads: [{ CaptureWriter.copyToClipboard(results) }]) { pasted in
            if pasted == 0 {
                let what = total == 1 ? "Copied" : "Copied \(total)"
                Toast.show("\(what). Press ⌘V in \(destination.name)", symbol: "doc.on.clipboard.fill", tint: .white, on: screen)
            } else {
                Log.info("send: pasted \(total) into \(destination.name)")
                Toast.show(total == 1 ? "Pasted into \(destination.name)" : "Pasted \(total) captures into \(destination.name)", on: screen)
            }
        }
    }

    /// Opens a capture in Quick Look. The arrow keys there move through the
    /// rest of the pile. Unlike a click on the thumbnail, it stays in the pile.
    /// An opened-out row stays open while Quick Look is up, even with the
    /// pointer away from it, so every capture stays in reach.
    private func quickLook(_ result: CaptureResult) {
        guard let index = results.firstIndex(where: { $0.fileURL == result.fileURL }) else { return }
        quickLooking = true
        dismissTimer?.invalidate()
        QuickLook.shared.show(results.map(\.fileURL), at: index) { [weak self] in
            self?.quickLooking = false
            self?.keepSpreadUntil = Date().addingTimeInterval(Self.spreadAfterQuickLook)
            self?.scheduleDismiss()
        }
    }

    private func save(_ result: CaptureResult, from view: PreviewView?) {
        do {
            let url = try CaptureWriter.save(result, to: settings.saveFolder)
            Log.info("saved \(url.path)")
            flash("Saved to \(settings.saveFolder.lastPathComponent)", on: view, for: result)
        } catch {
            Log.info("save failed: \(error.localizedDescription)")
            flash("Could not save", on: view, for: result, failed: true)
        }
    }

    /// Confirms an action on one thumbnail. A lone thumbnail is then put
    /// away; in a pile it stays, so the rest can still be sent together.
    private func flash(_ message: String, on view: PreviewView?, for result: CaptureResult, failed: Bool = false) {
        let inRow = results.count > 1
        if failed {
            view?.showMessage(message, symbol: "exclamationmark.triangle.fill", tint: .systemYellow, hideAfter: inRow ? 1.4 : nil)
        } else {
            view?.showMessage(message, hideAfter: inRow ? 1.4 : nil)
        }
        guard !inRow else { return }
        dismissTimer?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            self?.remove(result)
        }
    }

    /// Where a view is on screen right now, partway through a move included.
    private static func screenFrame(of view: NSView, in window: NSWindow) -> NSRect {
        var local = view.frame
        if let moving = view.layer?.presentation(), view.layer?.animationKeys()?.isEmpty == false {
            local = moving.frame
        }
        let inWindow = view.superview?.convert(local, to: nil) ?? local
        return window.convertToScreen(inWindow)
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
    var onQuickLook: (() -> Void)?
    var onClose: (() -> Void)?
    var onOpen: (() -> Void)?
    var onDragEnded: ((_ dropped: Bool) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    private(set) var isHovering = false
    private(set) var isDragging = false
    /// Another thumbnail lies on top of this one, so it ignores the pointer.
    var isCovered = false
    /// What the trash button says it does.
    var removeToolTip = "Remove" {
        didSet {
            removeButton?.toolTip = removeToolTip
            removeButton?.setAccessibilityLabel(removeToolTip)
        }
    }

    private var removeButton: NSButton?
    private let result: CaptureResult
    var fileURL: URL { result.fileURL }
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

        let remove = makeButton("trash", "Remove", #selector(closePressed), tint: .systemRed)
        removeButton = remove
        let buttons = NSStackView(views: [
            makeButton("eye", "Quick Look", #selector(quickLookPressed)),
            makeButton("doc.on.doc", "Copy", #selector(copyPressed)),
            makeButton("square.and.arrow.down", "Save", #selector(savePressed)),
            remove,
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

    /// Picks up a pointer that was already over the view when it appeared.
    func syncHover() {
        guard !isCovered, let window else { return }
        let inside = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        guard inside != isHovering else { return }
        isHovering = inside
        buttonBar.alphaValue = inside ? 1 : 0
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func makeButton(_ symbol: String, _ label: String, _ action: Selector, tint: NSColor = .white) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.contentTintColor = tint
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
    @objc private func quickLookPressed() { onQuickLook?() }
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

    override func hitTest(_ point: NSPoint) -> NSView? {
        isCovered ? nil : super.hitTest(point)
    }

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
