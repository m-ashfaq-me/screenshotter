import AppKit
import QuartzCore
import ScreenshotterCore

/// What the overlay tells its owner. Points are display-local, top-left origin.
@MainActor
protocol OverlayDelegate: AnyObject {
    func overlay(_ displayID: CGDirectDisplayID, pointerMovedTo local: CGPoint)
    func overlayScrolled(_ event: NSEvent)
    func overlayConfirmed()
    func overlayCancelled()
    func overlayStepped(_ direction: StepDirection)
    func overlayToggledDebug()
}

/// A borderless window covering one display, showing that display's frozen
/// frame. Because it sits above everything and takes the mouse and scroll
/// events, the app underneath never scrolls or reacts while the user picks.
///
/// It is a non-activating panel: it becomes the key window (so Esc works)
/// without making Screenshotter the active app, which would make the app
/// underneath close its menus and popovers.
final class OverlayWindow: NSPanel {
    let displayID: CGDirectDisplayID
    let overlayView: OverlayView

    init(frame: DisplayFrame, delegate: OverlayDelegate) {
        displayID = frame.displayID
        let screenFrame = frame.screen.frame
        overlayView = OverlayView(
            frame: NSRect(origin: .zero, size: screenFrame.size),
            image: frame.image, scale: frame.geometry.scale, displayID: frame.displayID
        )
        overlayView.delegate = delegate
        super.init(contentRect: screenFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isMovable = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = overlayView
        setFrame(screenFrame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Draws the frozen frame, dims everything except the selection, and outlines
/// the selection. Layers only, no `draw(_:)`, so moving the highlight costs
/// well under a frame.
final class OverlayView: NSView {
    weak var delegate: OverlayDelegate?
    let displayID: CGDirectDisplayID

    private let imageLayer = CALayer()
    private let dimLayer = CAShapeLayer()
    private let debugLayer = CALayer()
    private let borderLayer = CAShapeLayer()
    private let labelLayer = CATextLayer()
    private let hintLayer = CATextLayer()
    private let scale: CGFloat

    private var selection: CGRect?        // display-local points, top-left origin
    private var selectionLabel: String?
    private var debugCandidates: [Candidate] = []
    private var debugOrigin: CGPoint = .zero

    private static let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    private static let hintFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    init(frame: NSRect, image: CGImage, scale: CGFloat, displayID: CGDirectDisplayID) {
        self.scale = scale
        self.displayID = displayID
        super.init(frame: frame)

        // Layer-hosting view: we own the layer tree.
        let root = CALayer()
        root.backgroundColor = NSColor.black.cgColor
        layer = root
        wantsLayer = true

        imageLayer.contents = image
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .nearest
        root.addSublayer(imageLayer)

        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = NSColor.black.withAlphaComponent(0.32).cgColor
        root.addSublayer(dimLayer)

        root.addSublayer(debugLayer)

        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor.controlAccentColor.cgColor
        borderLayer.lineWidth = 2
        root.addSublayer(borderLayer)

        configure(labelLayer, font: Self.labelFont)
        root.addSublayer(labelLayer)

        configure(hintLayer, font: Self.hintFont)
        hintLayer.string = "  Scroll to resize  ·  Click to capture  ·  Esc to cancel  "
        root.addSublayer(hintLayer)

        let options: NSTrackingArea.Options = [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func configure(_ text: CATextLayer, font: NSFont) {
        text.font = font
        text.fontSize = font.pointSize
        text.foregroundColor = NSColor.white.cgColor
        text.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        text.cornerRadius = 5
        text.alignmentMode = .center
        text.contentsScale = scale
        text.isHidden = true
    }

    // MARK: Updates from the controller

    func setSelection(_ rect: CGRect?, label: String?) {
        selection = rect
        selectionLabel = label
        redraw()
    }

    /// Candidates in global points; `origin` is this display's global origin.
    func setDebugCandidates(_ candidates: [Candidate], displayOrigin origin: CGPoint) {
        debugCandidates = candidates
        debugOrigin = origin
        redraw()
    }

    func showHint() {
        let size = (hintLayer.string as? String ?? "").size(withAttributes: [.font: Self.hintFont])
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hintLayer.frame = CGRect(
            x: ((bounds.width - size.width) / 2).rounded(), y: 56,
            width: ceil(size.width), height: ceil(size.height) + 6
        )
        hintLayer.opacity = 1
        hintLayer.isHidden = false
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.hintLayer.opacity = 0   // implicit fade
        }
    }

    override func layout() {
        super.layout()
        redraw()
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        imageLayer.frame = bounds
        dimLayer.frame = bounds
        debugLayer.frame = bounds
        borderLayer.frame = bounds

        let dim = CGMutablePath()
        dim.addRect(bounds)

        if let selection {
            let rect = Geometry.viewRect(fromLocal: selection, viewHeight: bounds.height)
            dim.addRect(rect)
            // Outline just outside the selection so its contents stay clean,
            // pulled inside where the selection touches the screen edge.
            let outline = rect.insetBy(dx: -1, dy: -1).intersection(bounds.insetBy(dx: 1, dy: 1))
            borderLayer.path = CGPath(rect: outline, transform: nil)
            borderLayer.isHidden = false
            layoutLabel(around: rect)
        } else {
            borderLayer.isHidden = true
            labelLayer.isHidden = true
        }
        dimLayer.path = dim

        debugLayer.sublayers = nil
        for candidate in debugCandidates {
            let local = candidate.rect.offsetBy(dx: -debugOrigin.x, dy: -debugOrigin.y)
            let shape = CAShapeLayer()
            shape.frame = bounds
            shape.fillColor = nil
            shape.lineWidth = 1
            shape.strokeColor = Self.debugColor(for: candidate.sources).cgColor
            if candidate.sources == .visual { shape.lineDashPattern = [4, 3] }
            shape.path = CGPath(rect: Geometry.viewRect(fromLocal: local, viewHeight: bounds.height).insetBy(dx: 0.5, dy: 0.5), transform: nil)
            debugLayer.addSublayer(shape)
        }
    }

    private func layoutLabel(around rect: CGRect) {
        guard let text = selectionLabel else {
            labelLayer.isHidden = true
            return
        }
        let padded = "  \(text)  "
        let size = padded.size(withAttributes: [.font: Self.labelFont])
        let width = ceil(size.width)
        let height = ceil(size.height) + 4
        // Below the selection; above it when there is no room; inside it when
        // the selection fills the screen.
        var y = rect.minY - height - 6
        if y < 4 { y = rect.maxY + 6 }
        if y + height > bounds.height - 4 { y = rect.minY + 8 }
        var x = rect.minX
        if rect.minX <= 1 && rect.maxX >= bounds.width - 1 { x = rect.minX + 8 }
        x = min(max(x, 4), bounds.width - width - 4)

        labelLayer.string = padded
        labelLayer.frame = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
        labelLayer.isHidden = false
    }

    /// Debug colours: blue window, green accessibility, orange visual, gray
    /// display, purple when several sources agree.
    private static func debugColor(for sources: CandidateSource) -> NSColor {
        if sources.confirmationCount >= 2 { return .systemPurple }
        if sources.contains(.accessibility) { return .systemGreen }
        if sources.contains(.window) { return .systemBlue }
        if sources.contains(.visual) { return .systemOrange }
        return .systemGray
    }

    // MARK: Events

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func localPoint(_ event: NSEvent) -> CGPoint {
        Geometry.localPoint(fromView: convert(event.locationInWindow, from: nil), viewHeight: bounds.height)
    }

    override func mouseMoved(with event: NSEvent) {
        delegate?.overlay(displayID, pointerMovedTo: localPoint(event))
    }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        delegate?.overlay(displayID, pointerMovedTo: localPoint(event))
    }

    override func mouseDragged(with event: NSEvent) {
        delegate?.overlay(displayID, pointerMovedTo: localPoint(event))
    }

    override func mouseUp(with event: NSEvent) {
        delegate?.overlay(displayID, pointerMovedTo: localPoint(event))
        delegate?.overlayConfirmed()
    }

    override func rightMouseUp(with event: NSEvent) {
        delegate?.overlayCancelled()
    }

    override func scrollWheel(with event: NSEvent) {
        delegate?.overlayScrolled(event)
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: delegate?.overlayCancelled()                   // Esc
        case 36, 76, 49: delegate?.overlayConfirmed()           // Return, Enter, Space
        case 126, 24, 69: delegate?.overlayStepped(.larger)     // Up, =, keypad +
        case 125, 27, 78: delegate?.overlayStepped(.smaller)    // Down, -, keypad -
        case 2: delegate?.overlayToggledDebug()                 // D
        default: break
        }
    }

    // Swallow the system beep for keys we do not handle.
    override func performKeyEquivalent(with event: NSEvent) -> Bool { true }
}
