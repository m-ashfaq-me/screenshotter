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
    /// An arrow key: move to the neighbouring box in that direction.
    func overlayMoved(_ direction: MoveDirection)
    /// Shift and an arrow key: add the next list item that way to the
    /// selection, or give one back.
    func overlayExtended(_ direction: MoveDirection)
    /// A trackpad pinch, which resizes like scrolling does. `magnification`
    /// is the change since the last call, positive when the fingers spread.
    func overlayPinched(magnification: CGFloat, gestureBegan: Bool)
    func overlayToggledDebug()
    /// T was pressed, or the chip's button clicked: switch between picking
    /// elements and selecting text.
    func overlayToggledTextMode()
    /// The chip's `−` or `+` was clicked: what the keys do, without moving
    /// the pointer off the chip.
    func overlayChipZoomed(_ direction: StepDirection)
    /// One of the chip's arrows was clicked: what the arrow key does,
    /// without moving the pointer off the chip.
    func overlayChipMoved(_ direction: MoveDirection)
    /// The pointer went onto the chip or onto the box's edge, to use it.
    /// The selection must stay as it is.
    func overlayPointerHoldsBox()
    /// The user dragged the box's edges. `rect` is display-local.
    func overlay(_ displayID: CGDirectDisplayID, resizedBoxTo rect: CGRect)
    /// The user copied text on this display. `closing` is true when the
    /// capture should end with it (Return), false when it stays open.
    func overlay(_ displayID: CGDirectDisplayID, copiedText text: String, closing: Bool)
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
    /// lines of text in the focused box, so that text stays at full brightness
    /// while the rest recedes.
    private let textLiftLayer = CALayer()
    private let textMaskLayer = CAShapeLayer()
    private let textSelectionLayer = CAShapeLayer()
    /// The outline, drawn like the macOS screenshot tool's selection: a
    /// hairline of white dashes over a dark line, so it shows on light and
    /// dark content alike, with square corners.
    private let borderShadeLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    /// Round white grips on the corners and the middle of each edge. The
    /// edges can always be dragged to make the box any size.
    private let handlesLayer = CAShapeLayer()
    /// Everything that moves with the outline, in drawing order.
    private var outlineLayers: [CAShapeLayer] { [borderShadeLayer, borderLayer, handlesLayer] }
    private let labelLayer = CATextLayer()
    private let hintBanner: HintBanner
    private let actionBar: TextActionBar
    private let chip: SelectionChip
    private var chipState: SelectionChip.State?
    private let image: CGImage
    private let scale: CGFloat

    enum Mode { case elements, text }
    private(set) var mode: Mode = .elements
    /// Lines of text in the focused box, display-local points. `nil` until read.
    private var textLines: [TextLine]?
    private var textAnchor: CGPoint?
    private var textRanges: TextSelection.Ranges = [:]
    private var isDraggingText = false

    private enum Hint {
        static let cancel = HintBanner.Item(glyph: .key("esc"), label: "Cancel")
        static let elements: [HintBanner.Item] = [
            .init(glyph: .symbol("arrow.up.and.down"), label: "Resize"),
            .init(glyph: .symbol("arrow.up.left.and.arrow.down.right"), label: "Drag edges"),
            .init(glyph: .symbol("arrowkeys"), label: "Move"),
            .init(glyph: .key("\u{21E7}\u{2193}"), label: "More rows"),
            .init(glyph: .symbol("cursorarrow.click"), label: "Capture"),
            .init(glyph: .key("T"), label: "Text"),
            cancel,
        ]
        static let reading: [HintBanner.Item] = [.init(glyph: .symbol("text.viewfinder"), label: "Reading text…")]
        static let close = HintBanner.Item(glyph: .key("esc"), label: "Close")
        static let text: [HintBanner.Item] = [
            .init(glyph: .symbol("character.cursor.ibeam"), label: "Drag to select"),
            .init(glyph: .key("\u{23CE}"), label: "Copy and close"),
            .init(glyph: .key("\u{2318}C"), label: "Copy"),
            .init(glyph: .key("T"), label: "Elements"),
            close,
        ]
        static let noText: [HintBanner.Item] = [
            .init(glyph: .symbol("text.viewfinder"), label: "No text in this box"),
            .init(glyph: .symbol("arrow.up.and.down"), label: "Scroll to resize"),
            .init(glyph: .key("T"), label: "Elements"),
            close,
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
        actionBar = TextActionBar(scale: scale)
        chip = SelectionChip(scale: scale)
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

        borderShadeLayer.fillColor = nil
        borderShadeLayer.strokeColor = NSColor.black.withAlphaComponent(0.5).cgColor
        borderShadeLayer.lineWidth = 1
        root.addSublayer(borderShadeLayer)

        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor.white.cgColor
        borderLayer.lineWidth = 1
        borderLayer.lineDashPattern = [4, 3]
        root.addSublayer(borderLayer)

        handlesLayer.fillColor = NSColor.white.cgColor
        handlesLayer.strokeColor = NSColor.black.withAlphaComponent(0.28).cgColor
        handlesLayer.lineWidth = 0.5
        handlesLayer.shadowColor = NSColor.black.cgColor
        handlesLayer.shadowOpacity = 0.35
        handlesLayer.shadowRadius = 1.5
        handlesLayer.shadowOffset = CGSize(width: 0, height: -0.5)
        root.addSublayer(handlesLayer)
        for layer in outlineLayers { layer.isHidden = true }

        configure(labelLayer, font: Self.labelFont)
        root.addSublayer(labelLayer)

        root.addSublayer(hintBanner.layer)
        root.addSublayer(chip.layer)
        root.addSublayer(actionBar.layer)

        allowedTouchTypes = [.indirect]   // trackpad touches, for the pinch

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

    /// Shows the chip against the selection. `nil` hides it.
    func setChip(_ state: SelectionChip.State?) {
        chipState = state
        layoutChip()
    }

    private func layoutChip() {
        guard let state = chipState, let selection else {
            chip.hide()
            chipHovered = false
            return
        }
        chip.show(
            state,
            modeTitle: mode == .text ? "Elements" : "Text",
            // Kept off the Dock and menu bar in the frozen frame, as the hint
            // is: over the Dock's icons the chip is lost among them.
            around: Geometry.viewRect(fromLocal: selection, viewHeight: bounds.height), in: hintArea,
            avoiding: hintBanner.layer.isHidden ? [] : [hintBanner.layer.frame],
            // While the pointer is on it, so its buttons can be clicked
            // again and again as the box moves.
            keepingPosition: chipHovered
        )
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
    /// stays until the capture ends.
    func showHint() {
        let bounds = hintArea
        switch (mode, textLines) {
        case (.elements, _):
            hintBanner.show(Hint.elements, in: bounds, over: image)
        case (.text, nil):
            hintBanner.show(Hint.reading, in: bounds, over: image)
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

    /// The text found in the focused box, in display-local points. `nil`
    /// while it is being read.
    func setTextLines(_ lines: [TextLine]?, showingHint: Bool) {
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
        for rect in selectionViewRects {
            let viewRect = rect.insetBy(dx: -2, dy: -1)
            path.addRoundedRect(in: viewRect, cornerWidth: min(3, viewRect.height / 2), cornerHeight: min(3, viewRect.height / 2))
        }
        textSelectionLayer.frame = bounds
        textSelectionLayer.path = path
        textSelectionLayer.isHidden = ranges.isEmpty
        CATransaction.commit()
    }

    /// The highlighted areas, in view coordinates.
    private var selectionViewRects: [CGRect] {
        TextSelection.highlightRects(of: textRanges, in: textLines ?? []).map {
            Geometry.viewRect(fromLocal: $0, viewHeight: bounds.height)
        }
    }

    private func clearTextSelection() {
        textAnchor = nil
        isDraggingText = false
        setTextRanges([:])
        showActionBar()
    }

    /// Every word in the focused box.
    private var allTextRanges: TextSelection.Ranges {
        var ranges: TextSelection.Ranges = [:]
        for (index, line) in (textLines ?? []).enumerated() where !line.words.isEmpty {
            ranges[index] = 0...(line.words.count - 1)
        }
        return ranges
    }

    func selectAllText() {
        guard mode == .text, textLines != nil else { return }
        setTextRanges(allTextRanges)
        showActionBar()
    }

    /// Puts the action bar up. With a selection it sits next to it and
    /// offers Copy and Copy All; with none, as when text mode has just
    /// opened, it sits beside the chip and offers Copy All, so the whole
    /// box is one click away. The selection stays until the user starts
    /// another, leaves text mode or closes the overlay.
    func showActionBar() {
        guard mode == .text, let lines = textLines, !lines.isEmpty else {
            actionBar.hide()
            return
        }
        var avoiding: [CGRect] = hintBanner.layer.isHidden ? [] : [hintBanner.layer.frame]
        let rects = selectionViewRects
        if rects.isEmpty, let chipFrame = chip.frame {
            // Next to the chip, so the box's controls are in one place and
            // nothing covers the text.
            actionBar.show([.copyAll], near: chipFrame, beside: true, in: bounds, avoiding: [])
            return
        }
        if let frame = chip.frame { avoiding.append(frame) }
        if let first = rects.first {
            let anchor = rects.dropFirst().reduce(first) { $0.union($1) }
            // Text is selected: only Copy. Copy All is offered when nothing
            // is selected.
            actionBar.show([.copy], near: anchor, in: bounds, avoiding: avoiding)
        } else {
            let box = selection.map { Geometry.viewRect(fromLocal: $0, viewHeight: bounds.height) } ?? bounds
            actionBar.show([.copyAll], near: box, in: bounds, avoiding: avoiding)
        }
    }

    /// Copies the selection, or everything in the box when nothing is
    /// selected. `closing` ends the capture; otherwise the overlay stays as
    /// it is and the bar confirms the copy.
    private func copyText(all: Bool = false, closing: Bool) {
        guard mode == .text, let lines = textLines else { return }
        // Copying everything leaves the selection as it is.
        let everything = all || textRanges.isEmpty
        let text = TextSelection.text(of: everything ? allTextRanges : textRanges, in: lines)
        guard !text.isEmpty else { return }
        if !closing {
            showActionBar()
            actionBar.flashCopied(everything ? .copyAll : .copy)
        }
        delegate?.overlay(displayID, copiedText: text, closing: closing)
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
        for layer in outlineLayers { layer.frame = bounds }
        textLiftLayer.frame = bounds
        CATransaction.commit()
        applySelection(animated: false)
        applyTextLines(animated: false)
        redrawDebug()
    }

    // MARK: Drawing

    private static func boxPath(_ rect: CGRect) -> CGPath {
        CGPath(rect: rect, transform: nil)
    }

    /// A grip on each corner and the middle of each edge of `rect`. Always
    /// eight circles, so a spring can carry them from one box to the next.
    private static func gripsPath(_ rect: CGRect) -> CGPath {
        let grips = CGMutablePath()
        let d = Self.gripDiameter
        for x in [rect.minX, rect.midX, rect.maxX] {
            for y in [rect.minY, rect.midY, rect.maxY] where !(x == rect.midX && y == rect.midY) {
                grips.addEllipse(in: CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d))
            }
        }
        return grips
    }
    private static let gripDiameter: CGFloat = 8

    /// The paths of `outlineLayers`, in the same order, for the outline `rect`.
    private static func outlinePaths(_ rect: CGRect) -> [CGPath] {
        [boxPath(rect), boxPath(rect), gripsPath(rect)]
    }

    /// The whole view with a hole where the selection is (even-odd fill).
    private static func dimPath(bounds: CGRect, hole: CGRect?) -> CGPath {
        let path = CGMutablePath()
        path.addRect(bounds)
        if let hole, hole.width > 0, hole.height > 0 { path.addPath(boxPath(hole)) }
        return path
    }

    /// The outline for a selection: the hairline sits just outside the box
    /// so its contents stay clean, pulled inside where the box touches the
    /// screen edge.
    private func outlineRect(for rect: CGRect) -> CGRect {
        let outline = rect.insetBy(dx: -0.5, dy: -0.5).intersection(bounds.insetBy(dx: 0.5, dy: 0.5))
        return outline.isNull || outline.isEmpty ? rect : outline
    }

    /// Moves the dimming hole, the outline, its grips and the label to the
    /// current selection. When animated, each glides from wherever it is on
    /// screen right now, so a new step can interrupt the previous one
    /// mid-flight.
    private func applySelection(animated requested: Bool) {
        let animated = requested && !Motion.isReduced
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let selection else {
            dimLayer.removeAnimation(forKey: Motion.animationKey)
            dimLayer.path = Self.dimPath(bounds: bounds, hole: nil)
            for layer in outlineLayers {
                layer.removeAnimation(forKey: Motion.animationKey)
                layer.isHidden = true
            }
            labelLayer.isHidden = true
            hasVisibleSelection = false
            layoutChip()
            return
        }

        let rect = Geometry.viewRect(fromLocal: selection, viewHeight: bounds.height)
        let outline = outlineRect(for: rect)

        // Text mode dims the whole screen evenly, the box included: its
        // text is lifted back out by `textLiftLayer`. The outline stays, to
        // show which box the text comes from.
        let newDim = Self.dimPath(bounds: bounds, hole: mode == .elements ? rect : nil)
        let newOutline = Self.outlinePaths(outline)

        var fromDim: CGPath?
        var fromOutline: [CGPath]?
        if animated {
            if hasVisibleSelection {
                fromDim = dimLayer.presentation()?.path ?? dimLayer.path
                fromOutline = zip(outlineLayers, newOutline).map { layer, new in layer.presentation()?.path ?? layer.path ?? new }
            } else {
                // First appearance: settle inward from slightly larger.
                let start = rect.insetBy(dx: -10, dy: -10)
                fromDim = Self.dimPath(bounds: bounds, hole: mode == .elements ? start : nil)
                fromOutline = Self.outlinePaths(start)
            }
        }

        dimLayer.path = newDim
        for (layer, path) in zip(outlineLayers, newOutline) {
            layer.path = path
            layer.isHidden = false
        }
        // Grips crowd a tiny box; its edges can still be dragged.
        handlesLayer.isHidden = outline.width < 40 || outline.height < 24

        if animated, let fromDim, let fromOutline {
            let dimSpring = Motion.spring("path")
            dimSpring.fromValue = fromDim
            dimSpring.toValue = newDim
            dimLayer.add(dimSpring, forKey: Motion.animationKey)

            for (layer, (from, to)) in zip(outlineLayers, zip(fromOutline, newOutline)) {
                let spring = Motion.spring("path")
                spring.fromValue = from
                spring.toValue = to
                layer.add(spring, forKey: Motion.animationKey)
                if !hasVisibleSelection {
                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = 0
                    fade.toValue = 1
                    fade.duration = 0.14
                    layer.add(fade, forKey: "appear")
                }
            }
        } else {
            dimLayer.removeAnimation(forKey: Motion.animationKey)
            for layer in outlineLayers { layer.removeAnimation(forKey: Motion.animationKey) }
        }
        if mode == .elements {
            layoutLabel(around: rect, animated: animated && hasVisibleSelection)
        } else {
            labelLayer.isHidden = true
        }
        layoutChip()
        hasVisibleSelection = true
    }

    /// The end of the dial: the outline gives a little in the direction the
    /// user pushed (outward for larger, inward for smaller) and springs
    /// back, like a list scrolled past its end. It shows there is nothing
    /// further that way, also where there is no trackpad to tap back.
    func bounce(_ direction: StepDirection) {
        guard let selection, !Motion.isReduced, !borderLayer.isHidden else { return }
        let rect = Geometry.viewRect(fromLocal: selection, viewHeight: bounds.height)
        // Less give on a small box, so a button does not double in size.
        let give = min(6, max(2, min(rect.width, rect.height) * 0.08))
        let pushed = rect.insetBy(dx: direction == .larger ? -give : give, dy: direction == .larger ? -give : give)
        guard pushed.width > 0, pushed.height > 0 else { return }

        func animation(from rest: CGPath?, to peak: CGPath) -> CAKeyframeAnimation? {
            guard let rest else { return nil }
            let bounce = CAKeyframeAnimation(keyPath: "path")
            bounce.values = [rest, peak, rest]
            bounce.keyTimes = [0, 0.35, 1]
            bounce.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
            bounce.duration = 0.26
            return bounce
        }
        for (layer, peak) in zip(outlineLayers, Self.outlinePaths(outlineRect(for: pushed))) {
            if let bounce = animation(from: layer.path, to: peak) { layer.add(bounce, forKey: "bounce") }
        }
        // The bright area moves with the outline. Text mode has none.
        if mode == .elements, let dim = animation(from: dimLayer.path, to: Self.dimPath(bounds: bounds, hole: pushed)) {
            dimLayer.add(dim, forKey: "bounce")
        }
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

    // The banner's close button. A press that starts on it never captures.
    private var closePressed = false
    private var closeHovered = false

    private func isOnCloseButton(_ event: NSEvent) -> Bool {
        hintBanner.closeFrame?.contains(convert(event.locationInWindow, from: nil)) ?? false
    }

    private func updateCloseHover(_ event: NSEvent) {
        let hovered = isOnCloseButton(event)
        let action = hovered ? nil : barAction(event)
        actionBar.setHighlighted(action)
        let wasOnControl = closeHovered || barHovered || chipHovered
        barHovered = action != nil
        let point = convert(event.locationInWindow, from: nil)
        let onChip = !hovered && action == nil && chip.contains(point)
        chip.setHighlighted(onChip ? chip.target(at: point) : nil)
        if onChip, !chipHovered { delegate?.overlayPointerHoldsBox() }
        let leftChip = chipHovered && !onChip
        chipHovered = onChip
        // Off the chip it goes back against the box, which its buttons may
        // have moved.
        if leftChip { layoutChip() }
        if hovered != closeHovered {
            closeHovered = hovered
            hintBanner.setCloseHighlighted(hovered)
        }
        let onControl = closeHovered || barHovered || chipHovered
        if onControl != wasOnControl { (onControl ? NSCursor.arrow : modeCursor).set() }

        // On the box's edge the pointer takes hold of it: the cursor says the
        // edge can be dragged, and the box stops following the pointer so it
        // is still there when the drag starts.
        let edges = onControl ? [] : resizeEdges(at: localPoint(event))
        if !edges.isEmpty {
            resizeCursor(for: edges).set()
            if !resizeHovered { delegate?.overlayPointerHoldsBox() }
        } else if resizeHovered, !onControl {
            modeCursor.set()
        }
        resizeHovered = !edges.isEmpty
    }

    // MARK: Resizing the box
    //
    // The box can always be dragged by its edges and corners to any size,
    // for a region that no element's box fits. It works the same for a
    // picture and for text. Rectangles here are display-local, origin
    // top-left, like `selection`.

    private struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1), right = Edges(rawValue: 2)
        static let top = Edges(rawValue: 4), bottom = Edges(rawValue: 8)
    }
    private var resizing: (edges: Edges, start: CGRect)?
    private var resizeHovered = false
    private static let edgeReach: CGFloat = 8
    private static let minimumBox = CGSize(width: 32, height: 16)

    /// The edges of the box within reach of `point`.
    private func resizeEdges(at point: CGPoint) -> Edges {
        guard let box = selection else { return [] }
        let reach = Self.edgeReach
        guard box.insetBy(dx: -reach, dy: -reach).contains(point) else { return [] }
        var edges: Edges = []
        if abs(point.x - box.minX) <= reach { edges.insert(.left) } else if abs(point.x - box.maxX) <= reach { edges.insert(.right) }
        if abs(point.y - box.minY) <= reach { edges.insert(.top) } else if abs(point.y - box.maxY) <= reach { edges.insert(.bottom) }
        return edges
    }

    private func resizeCursor(for edges: Edges) -> NSCursor {
        let sideways = !edges.isDisjoint(with: [.left, .right])
        let upDown = !edges.isDisjoint(with: [.top, .bottom])
        guard sideways, upDown else { return sideways ? .resizeLeftRight : .resizeUpDown }
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition = edges.contains(.top)
                ? (edges.contains(.left) ? .topLeft : .topRight)
                : (edges.contains(.left) ? .bottomLeft : .bottomRight)
            return .frameResize(position: position, directions: .all)
        }
        return .crosshair
    }

    private func resizeBox(to point: CGPoint) {
        guard let (edges, start) = resizing else { return }
        let x = min(max(point.x, 0), bounds.width), y = min(max(point.y, 0), bounds.height)
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        if edges.contains(.left) { minX = min(x, maxX - Self.minimumBox.width) }
        if edges.contains(.right) { maxX = max(x, minX + Self.minimumBox.width) }
        if edges.contains(.top) { minY = min(y, maxY - Self.minimumBox.height) }
        if edges.contains(.bottom) { maxY = max(y, minY + Self.minimumBox.height) }
        selection = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        applySelection(animated: false)
    }

    // The action bar's buttons, handled like the close button: a press that
    // starts on one never starts a selection.
    private var barPressed: TextActionBar.Action?
    private var barHovered = false

    // The chip on the selection. While the pointer is on it the selection
    // does not follow the pointer, and a click there never captures.
    private var chipHovered = false
    /// Set while a press that began on the chip is down; the inner value is
    /// the control it began on, nil for the chip's background.
    private var chipPressed: SelectionChip.Target??

    private func barAction(_ event: NSEvent) -> TextActionBar.Action? {
        actionBar.action(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        updateCloseHover(event)
        guard mode == .elements, !closeHovered, !chipHovered, !resizeHovered, resizing == nil else { return }
        delegate?.overlay(displayID, pointerMovedTo: localPoint(event))
    }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        guard mode == .elements else { return }
        delegate?.overlay(displayID, pointerMovedTo: localPoint(event))
    }

    override func mouseDown(with event: NSEvent) {
        closePressed = isOnCloseButton(event)
        barPressed = closePressed ? nil : barAction(event)
        let point = convert(event.locationInWindow, from: nil)
        chipPressed = !closePressed && barPressed == nil && chip.contains(point) ? .some(chip.target(at: point)) : nil
        guard !closePressed, barPressed == nil, chipPressed == nil else { return }
        let edges = resizeEdges(at: localPoint(event))
        if !edges.isEmpty, let box = selection {
            resizing = (edges, box)
            return
        }
        guard mode == .text else { return }
        clearTextSelection()
        textAnchor = localPoint(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !closePressed, barPressed == nil, chipPressed == nil else { return }
        // In elements mode the box holds still while the button is down:
        // pressing a trackpad drags the pointer a little, and the click
        // must capture the box that was on screen when it began.
        if resizing != nil {
            // In text mode the text is read again for the new box when the
            // drag ends.
            setTextRanges([:])
            actionBar.hide()
            resizeBox(to: localPoint(event))
            return
        }
        guard mode == .text else { return }
        guard let anchor = textAnchor else { return }
        let point = localPoint(event)
        // A few points of slack, so a click with a shaky hand is not a drag.
        if !isDraggingText, hypot(point.x - anchor.x, point.y - anchor.y) < 3 { return }
        isDraggingText = true
        actionBar.hide()   // back, next to the selection, when the drag ends
        selectText(from: anchor, to: point)
    }

    override func mouseUp(with event: NSEvent) {
        if closePressed {
            closePressed = false
            if isOnCloseButton(event) { delegate?.overlayCancelled() }
            return
        }
        if let pressed = barPressed {
            barPressed = nil
            if barAction(event) == pressed { copyText(all: pressed == .copyAll, closing: false) }
            return
        }
        if let pressed = chipPressed {
            chipPressed = nil
            let point = convert(event.locationInWindow, from: nil)
            guard let target = pressed, chip.target(at: point) == target else { return }
            switch target {
            case .smaller: delegate?.overlayChipZoomed(.smaller)
            case .larger: delegate?.overlayChipZoomed(.larger)
            case let .move(direction): delegate?.overlayChipMoved(direction)
            case .mode: delegate?.overlayToggledTextMode()
            }
            return
        }
        if let (_, start) = resizing {
            resizing = nil
            if let box = selection, !Self.isSame(box, start) {
                delegate?.overlay(displayID, resizedBoxTo: box)
            }
            return
        }
        guard mode == .text else {
            delegate?.overlayConfirmed()
            return
        }
        defer { textAnchor = nil; isDraggingText = false }
        // Nothing is copied yet: the selection stays, with the action bar
        // beside it, until the user copies it or starts another.
        if isDraggingText {
            showActionBar()
            return
        }
        // Double click takes a word, triple click a line, as in a document.
        // A single click clears the selection, which mouseDown already did.
        guard event.clickCount >= 2, let lines = textLines,
              let position = TextSelection.position(at: localPoint(event), in: lines, maxDistance: 6)
        else { return }
        let lastWord = lines[position.line].words.count - 1
        setTextRanges([position.line: event.clickCount == 2 ? position.word...position.word : 0...lastWord])
        showActionBar()
    }

    // A right click does nothing. It used to cancel, but on a trackpad a
    // two-finger tap is a right click, and one slips out easily at the end
    // of a two-finger scroll. Esc and the banner's close button cancel.
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}

    override func scrollWheel(with event: NSEvent) {
        // In text mode this resizes the box the text is read from.
        delegate?.overlayScrolled(event)
    }

    // MARK: Pinch
    //
    // The overlay does not make Screenshotter the active app, and the system
    // sends its own pinch events (`magnify`) only to the active app. Raw
    // touches do reach the view under the pointer, so the pinch is read from
    // those: the change in distance between two fingers.

    private enum Pinch {
        /// Finger travel (points on the trackpad) that counts as a
        /// magnification of 1. A comfortable pinch is 100 to 150.
        static let travelPerUnit: CGFloat = 250
        /// The distance must change this much before a pinch starts, so the
        /// wobble of a two-finger scroll is not taken for one.
        static let deadZone: CGFloat = 12
    }
    private var pinchStart: CGFloat?
    private var pinchLast: CGFloat?

    override func touchesBegan(with event: NSEvent) { trackPinch(event) }
    override func touchesMoved(with event: NSEvent) { trackPinch(event) }
    override func touchesEnded(with event: NSEvent) { trackPinch(event) }
    override func touchesCancelled(with event: NSEvent) { trackPinch(event) }

    private func trackPinch(_ event: NSEvent) {
        let touches = Array(event.touches(matching: .touching, in: self))
        guard touches.count == 2 else {
            pinchStart = nil
            pinchLast = nil
            return
        }
        let size = touches[0].deviceSize
        let distance = hypot(
            (touches[0].normalizedPosition.x - touches[1].normalizedPosition.x) * size.width,
            (touches[0].normalizedPosition.y - touches[1].normalizedPosition.y) * size.height
        )
        guard let start = pinchStart else {
            pinchStart = distance
            return
        }
        guard let last = pinchLast else {
            if abs(distance - start) > Pinch.deadZone {
                pinchLast = distance
                delegate?.overlayPinched(magnification: 0, gestureBegan: true)
            }
            return
        }
        pinchLast = distance
        delegate?.overlayPinched(magnification: (distance - last) / Pinch.travelPerUnit, gestureBegan: false)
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
        switch key {
        case 24, 69: delegate?.overlayStepped(.larger); return  // =, keypad +
        case 27, 78: delegate?.overlayStepped(.smaller); return // -, keypad -
        default: break
        }
        guard mode == .elements else {
            if key == 36 || key == 76 { copyText(closing: true) }   // Return, Enter
            return
        }
        let arrows: [Int: MoveDirection] = [123: .left, 124: .right, 126: .up, 125: .down]
        if let direction = arrows[key], event.modifierFlags.contains(.shift) {
            delegate?.overlayExtended(direction)
            return
        }
        switch key {
        case 36, 76, 49: delegate?.overlayConfirmed()           // Return, Enter, Space
        case 123: delegate?.overlayMoved(.left)
        case 124: delegate?.overlayMoved(.right)
        case 126: delegate?.overlayMoved(.up)
        case 125: delegate?.overlayMoved(.down)
        case 2: delegate?.overlayToggledDebug()                 // D
        default: break
        }
    }

    // Swallow the system beep for keys we do not handle. Arrow keys count as
    // function keys, which AppKit offers here first and, once this returns
    // true, never sends to `keyDown`. So they are passed on by hand. Command
    // shortcuts also arrive here and nowhere else.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return true }
        let key = Int(event.keyCode)
        if (123...126).contains(key) {
            keyDown(with: event)
        } else if mode == .text, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            if key == 8 { copyText(closing: false) }    // ⌘C
            if key == 0 { selectAllText() }             // ⌘A
        }
        return true
    }
}
