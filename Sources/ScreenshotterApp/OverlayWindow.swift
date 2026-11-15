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
    /// T was pressed: switch between picking elements and selecting text.
    func overlayToggledTextMode()
    /// The user selected text on this display and let go.
    func overlay(_ displayID: CGDirectDisplayID, copiedText text: String)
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
    /// Text mode: a second copy of the frame above the dimming, masked to the
    /// lines of text, so text stays at full brightness while the rest recedes.
    private let textLiftLayer = CALayer()
    private let textMaskLayer = CAShapeLayer()
    private let textSelectionLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let labelLayer = CATextLayer()
    private let hintBanner: HintBanner
    private let image: CGImage
    private let scale: CGFloat

    enum Mode { case elements, text }
    private(set) var mode: Mode = .elements
    /// Lines of text on this display, display-local points. `nil` until read.
    private var textLines: [TextLine]?
    private var textAnchor: CGPoint?
    private var textRanges: TextSelection.Ranges = [:]
    private var isDraggingText = false

    private enum Hint {
        static let cancel = HintBanner.Item(glyph: .key("esc"), label: "Cancel")
        static let elements: [HintBanner.Item] = [
            .init(glyph: .symbol("arrow.up.and.down"), label: "Scroll to resize"),
            .init(glyph: .symbol("cursorarrow.click"), label: "Click to capture"),
            .init(glyph: .key("T"), label: "Text"),
            cancel,
        ]
        static let reading: [HintBanner.Item] = [.init(glyph: .symbol("text.viewfinder"), label: "Reading text…")]
        static let text: [HintBanner.Item] = [
            .init(glyph: .symbol("character.cursor.ibeam"), label: "Drag across text to copy"),
            .init(glyph: .key("T"), label: "Elements"),
            cancel,
        ]
        static let noText: [HintBanner.Item] = [
            .init(glyph: .symbol("text.viewfinder"), label: "No text on this screen"),
            .init(glyph: .key("T"), label: "Elements"),
            cancel,
        ]
    }

    private var selection: CGRect?        // display-local points, top-left origin
    private var selectionLabel: String?
    /// True while an outline is on screen, so the next selection can glide
    /// from it instead of appearing from nowhere.
    private var hasVisibleSelection = false

    /// One spring drives every move of the highlight: quick, with a barely
    /// visible settle, so stepping feels physical without bouncing.
    private enum Motion {
        static let cornerRadius: CGFloat = 6
        static let animationKey = "selection"

        static func spring(_ keyPath: String) -> CASpringAnimation {
            let spring = CASpringAnimation(keyPath: keyPath)
            spring.mass = 1
            spring.stiffness = 420
            spring.damping = 36
            spring.duration = spring.settlingDuration
            return spring
        }

        static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    }
    private var debugCandidates: [Candidate] = []
    private var debugOrigin: CGPoint = .zero

    private static let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    init(frame: NSRect, image: CGImage, scale: CGFloat, displayID: CGDirectDisplayID) {
        self.scale = scale
        self.displayID = displayID
        self.image = image
        hintBanner = HintBanner(scale: scale)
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

        textLiftLayer.contents = image
        textLiftLayer.contentsGravity = .resize
        textLiftLayer.magnificationFilter = .nearest
        textLiftLayer.mask = textMaskLayer
        textLiftLayer.isHidden = true
        root.addSublayer(textLiftLayer)

        // The same idea as selected text in a document: the accent colour,
        // translucent, over the words.
        textSelectionLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.38).cgColor
        textSelectionLayer.isHidden = true
        root.addSublayer(textSelectionLayer)

        root.addSublayer(debugLayer)

        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor.controlAccentColor.cgColor
        borderLayer.lineWidth = 2
        borderLayer.lineJoin = .round
        root.addSublayer(borderLayer)

        configure(labelLayer, font: Self.labelFont)
        root.addSublayer(labelLayer)

        root.addSublayer(hintBanner.layer)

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
        let moved = !Self.isSame(rect, selection)
        selection = rect
        selectionLabel = label
        if moved {
            applySelection(animated: window != nil)
        } else if let rect, mode == .elements {
            // Same box, possibly new text. Leave any animation in flight alone.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layoutLabel(around: Geometry.viewRect(fromLocal: rect, viewHeight: bounds.height), animated: false)
            CATransaction.commit()
        }
    }

    private static func isSame(_ a: CGRect?, _ b: CGRect?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?):
            return abs(a.minX - b.minX) < 0.25 && abs(a.minY - b.minY) < 0.25
                && abs(a.width - b.width) < 0.25 && abs(a.height - b.height) < 0.25
        default: return false
        }
    }

    /// Candidates in global points; `origin` is this display's global origin.
    func setDebugCandidates(_ candidates: [Candidate], displayOrigin origin: CGPoint) {
        debugCandidates = candidates
        debugOrigin = origin
        redrawDebug()
    }

    /// Shows the hint for the current mode near the bottom of this display. It
    /// fades after a moment unless it reports something still in progress.
    func showHint() {
        let bounds = hintArea
        switch (mode, textLines) {
        case (.elements, _):
            hintBanner.show(Hint.elements, in: bounds, over: image)
        case (.text, nil):
            // Stays up until the text is in.
            hintBanner.show(Hint.reading, in: bounds, over: image, stays: true)
        case let (.text, lines?):
            hintBanner.show(lines.isEmpty ? Hint.noText : Hint.text, in: bounds, over: image)
        }
    }

    /// The view minus what the Dock and menu bar cover in the frozen frame.
    /// The overlay itself covers the whole screen, Dock included.
    private var hintArea: CGRect {
        guard let screen = window?.screen else { return bounds }
        let visible = screen.visibleFrame, full = screen.frame
        let area = CGRect(
            x: visible.minX - full.minX, y: visible.minY - full.minY,
            width: visible.width, height: visible.height
        ).intersection(bounds)
        return area.isNull || area.isEmpty ? bounds : area
    }

    // MARK: Text mode

    func setMode(_ newMode: Mode, showingHint: Bool) {
        guard newMode != mode else { return }
        mode = newMode
        clearTextSelection()
        applySelection(animated: false)
        redrawDebug()
        applyTextLines(animated: true)
        window?.invalidateCursorRects(for: self)
        (mode == .text ? NSCursor.iBeam : NSCursor.crosshair).set()
        if showingHint { showHint() }
    }

    /// The text found on this display, in display-local points.
    func setTextLines(_ lines: [TextLine], showingHint: Bool) {
        textLines = lines
        clearTextSelection()
        applyTextLines(animated: true)
        if showingHint, mode == .text { showHint() }
    }

    /// Brings the lines of text back to full brightness above the dimming.
    private func applyTextLines(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard mode == .text, let lines = textLines, !lines.isEmpty else {
            textLiftLayer.isHidden = true
            return
        }
        let path = CGMutablePath()
        for line in lines {
            let rect = Geometry.viewRect(fromLocal: line.rect, viewHeight: bounds.height).insetBy(dx: -4, dy: -2)
            path.addRoundedRect(in: rect, cornerWidth: min(4, rect.height / 2), cornerHeight: min(4, rect.height / 2))
        }
        textMaskLayer.frame = bounds
        textMaskLayer.path = path
        let wasHidden = textLiftLayer.isHidden
        textLiftLayer.isHidden = false
        if animated, wasHidden, !Motion.isReduced {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.18
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            textLiftLayer.add(fade, forKey: "appear")
        }
    }

    /// Selects from one point to another (display-local points), as a drag does.
    func selectText(from start: CGPoint, to end: CGPoint) {
        guard mode == .text, let lines = textLines else { return }
        setTextRanges(TextSelection.select(lines, from: start, to: end))
    }

    private func setTextRanges(_ ranges: TextSelection.Ranges) {
        guard ranges != textRanges else { return }
        textRanges = ranges
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = CGMutablePath()
        for rect in TextSelection.highlightRects(of: ranges, in: textLines ?? []) {
            let viewRect = Geometry.viewRect(fromLocal: rect, viewHeight: bounds.height).insetBy(dx: -2, dy: -1)
            path.addRoundedRect(in: viewRect, cornerWidth: min(3, viewRect.height / 2), cornerHeight: min(3, viewRect.height / 2))
        }
        textSelectionLayer.frame = bounds
        textSelectionLayer.path = path
        textSelectionLayer.isHidden = ranges.isEmpty
        CATransaction.commit()
    }

    private func clearTextSelection() {
        textAnchor = nil
        isDraggingText = false
        setTextRanges([:])
    }

    private func finishTextSelection() {
        let text = TextSelection.text(of: textRanges, in: textLines ?? [])
        guard !text.isEmpty else {
            clearTextSelection()
            return
        }
        delegate?.overlay(displayID, copiedText: text)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !Motion.isReduced else { return }
        // The dimming eases in instead of snapping on with the overlay.
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        dimLayer.add(fade, forKey: "appear")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        dimLayer.frame = bounds
        debugLayer.frame = bounds
        borderLayer.frame = bounds
        textLiftLayer.frame = bounds
        CATransaction.commit()
        applySelection(animated: false)
        applyTextLines(animated: false)
        redrawDebug()
    }

    // MARK: Drawing

    private static func roundedPath(_ rect: CGRect) -> CGPath {
        let radius = min(Motion.cornerRadius, max(0, min(rect.width, rect.height) / 2))
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// The whole view with a hole where the selection is (even-odd fill).
    private static func dimPath(bounds: CGRect, hole: CGRect?) -> CGPath {
        let path = CGMutablePath()
        path.addRect(bounds)
        if let hole, hole.width > 0, hole.height > 0 { path.addPath(roundedPath(hole)) }
        return path
    }

    /// Moves the dimming hole, the outline and the label to the current
    /// selection. When animated, each glides from wherever it is on screen
    /// right now, so a new step can interrupt the previous one mid-flight.
    private func applySelection(animated requested: Bool) {
        let animated = requested && !Motion.isReduced
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // Text mode dims the whole screen evenly; there is no element outline.
        guard mode == .elements, let selection else {
            dimLayer.removeAnimation(forKey: Motion.animationKey)
            borderLayer.removeAnimation(forKey: Motion.animationKey)
            dimLayer.path = Self.dimPath(bounds: bounds, hole: nil)
            borderLayer.isHidden = true
            labelLayer.isHidden = true
            hasVisibleSelection = false
            return
        }

        let rect = Geometry.viewRect(fromLocal: selection, viewHeight: bounds.height)
        // Outline just outside the selection so its contents stay clean,
        // pulled inside where the selection touches the screen edge.
        var outline = rect.insetBy(dx: -1, dy: -1).intersection(bounds.insetBy(dx: 1, dy: 1))
        if outline.isNull || outline.isEmpty { outline = rect }

        let newDim = Self.dimPath(bounds: bounds, hole: rect)
        let newBorder = Self.roundedPath(outline)

        var fromDim: CGPath?
        var fromBorder: CGPath?
        if animated {
            if hasVisibleSelection {
                fromDim = dimLayer.presentation()?.path ?? dimLayer.path
                fromBorder = borderLayer.presentation()?.path ?? borderLayer.path
            } else {
                // First appearance: settle inward from slightly larger.
                let start = rect.insetBy(dx: -10, dy: -10)
                fromDim = Self.dimPath(bounds: bounds, hole: start)
                fromBorder = Self.roundedPath(start)
            }
        }

        dimLayer.path = newDim
        borderLayer.path = newBorder
        borderLayer.isHidden = false

        if animated, let fromDim, let fromBorder {
            let dimSpring = Motion.spring("path")
            dimSpring.fromValue = fromDim
            dimSpring.toValue = newDim
            dimLayer.add(dimSpring, forKey: Motion.animationKey)

            let borderSpring = Motion.spring("path")
            borderSpring.fromValue = fromBorder
            borderSpring.toValue = newBorder
            borderLayer.add(borderSpring, forKey: Motion.animationKey)

            if !hasVisibleSelection {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.14
                borderLayer.add(fade, forKey: "appear")
            }
        } else {
            dimLayer.removeAnimation(forKey: Motion.animationKey)
            borderLayer.removeAnimation(forKey: Motion.animationKey)
        }
        layoutLabel(around: rect, animated: animated && hasVisibleSelection)
        hasVisibleSelection = true
    }

    private func redrawDebug() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        debugLayer.sublayers = nil
        guard mode == .elements else { return }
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

    /// Call inside a transaction with actions disabled.
    private func layoutLabel(around rect: CGRect, animated: Bool) {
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

        let wasHidden = labelLayer.isHidden
        let oldPosition = labelLayer.presentation()?.position ?? labelLayer.position

        labelLayer.string = padded
        labelLayer.frame = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
        labelLayer.cornerRadius = height / 2
        labelLayer.isHidden = false

        if animated, !wasHidden {
            // The size label rides along with the outline.
            let spring = Motion.spring("position")
            spring.fromValue = NSValue(point: oldPosition)
            spring.toValue = NSValue(point: labelLayer.position)
            labelLayer.add(spring, forKey: Motion.animationKey)
        } else if animated {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.14
            labelLayer.add(fade, forKey: "appear")
        }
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
        guard mode == .elements else { return }
        delegate?.overlay(displayID, pointerMovedTo: localPoint(event))
    }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        guard mode == .elements else { return }
        delegate?.overlay(displayID, pointerMovedTo: localPoint(event))
    }

    override func mouseDown(with event: NSEvent) {
        guard mode == .text else { return }
        clearTextSelection()
        textAnchor = localPoint(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .text else {
            delegate?.overlay(displayID, pointerMovedTo: localPoint(event))
            return
        }
        guard let anchor = textAnchor else { return }
        let point = localPoint(event)
        // A few points of slack, so a click with a shaky hand is not a drag.
        if !isDraggingText, hypot(point.x - anchor.x, point.y - anchor.y) < 3 { return }
        isDraggingText = true
        selectText(from: anchor, to: point)
    }

    override func mouseUp(with event: NSEvent) {
        guard mode == .text else {
            delegate?.overlay(displayID, pointerMovedTo: localPoint(event))
            delegate?.overlayConfirmed()
            return
        }
        defer { textAnchor = nil; isDraggingText = false }
        if isDraggingText {
            finishTextSelection()
            return
        }
        // Double click takes a word, triple click a line, as in a document.
        // A single click does nothing: nothing was chosen yet.
        guard event.clickCount >= 2, let lines = textLines,
              let position = TextSelection.position(at: localPoint(event), in: lines, maxDistance: 6)
        else { return }
        let lastWord = lines[position.line].words.count - 1
        setTextRanges([position.line: event.clickCount == 2 ? position.word...position.word : 0...lastWord])
        finishTextSelection()
    }

    override func rightMouseUp(with event: NSEvent) {
        delegate?.overlayCancelled()
    }

    override func scrollWheel(with event: NSEvent) {
        guard mode == .elements else { return }
        delegate?.overlayScrolled(event)
    }

    private var modeCursor: NSCursor { mode == .text ? .iBeam : .crosshair }

    override func cursorUpdate(with event: NSEvent) {
        modeCursor.set()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: modeCursor)
    }

    override func keyDown(with event: NSEvent) {
        let key = Int(event.keyCode)
        if key == 53 { delegate?.overlayCancelled(); return }           // Esc
        if key == 17 { delegate?.overlayToggledTextMode(); return }     // T
        guard mode == .elements else { return }
        switch key {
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
