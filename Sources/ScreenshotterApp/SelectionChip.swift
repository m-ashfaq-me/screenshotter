import AppKit
import QuartzCore
import ScreenshotterCore

/// The small control attached to the selection: `−` and `+` for a smaller
/// or larger box, four arrows that move it to the next box over, and a
/// button that switches between elements and text. The buttons do what the
/// keys do: `+` the parent, `−` the first child in reading order (retracing
/// the last steps first), an arrow the neighbour at the same size.
///
/// Plain layers, like the rest of the overlay; the overlay view does the hit
/// testing. It sits against the selection's edge so the pointer can go from
/// the selection straight onto it without crossing anything else.
@MainActor
final class SelectionChip {
    enum Target: Equatable {
        case smaller
        case larger
        case move(MoveDirection)
        case mode
    }

    /// What the chip shows besides its buttons.
    struct State: Equatable {
        /// False when nothing is larger than the box, which dims `+`.
        var canGrow: Bool
    }

    /// Add this to the overlay's layer tree.
    let layer = CALayer()

    private let scale: CGFloat
    private var targets: [(target: Target, layer: CALayer, frame: CGRect)] = []
    private var highlighted: Target?
    private var canGrow = true
    /// The chip plus the gap between it and the selection.
    private var hoverFrame: CGRect = .null

    private static let height: CGFloat = 28
    private static let gap: CGFloat = 6
    private static let font = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let zoomWidth: CGFloat = 26

    /// The glyph for a button, centred in `rect`: a minus, a plus, or an
    /// arrow. Layer coordinates, y growing upward.
    private static func glyphPath(for target: Target, in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        let half: CGFloat = 4.5, head: CGFloat = 3.5
        let mid = CGPoint(x: rect.midX, y: rect.midY)
        func line(_ a: CGPoint, _ b: CGPoint) {
            path.move(to: a)
            path.addLine(to: b)
        }
        switch target {
        case .smaller, .larger:
            line(CGPoint(x: mid.x - half, y: mid.y), CGPoint(x: mid.x + half, y: mid.y))
            if target == .larger { line(CGPoint(x: mid.x, y: mid.y - half), CGPoint(x: mid.x, y: mid.y + half)) }
        case let .move(direction):
            // A shaft along the direction with a head at its tip.
            let (dx, dy): (CGFloat, CGFloat) = switch direction {
            case .left: (-1, 0)
            case .right: (1, 0)
            case .up: (0, 1)
            case .down: (0, -1)
            }
            let tip = CGPoint(x: mid.x + dx * half, y: mid.y + dy * half)
            line(CGPoint(x: mid.x - dx * half, y: mid.y - dy * half), tip)
            path.move(to: CGPoint(x: tip.x - dx * head - dy * head, y: tip.y - dy * head + dx * head))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: tip.x - dx * head + dy * head, y: tip.y - dy * head - dx * head))
        case .mode:
            break
        }
        return path
    }

    init(scale: CGFloat) {
        self.scale = scale
        layer.isHidden = true
        layer.backgroundColor = NSColor(white: 0.11, alpha: 0.95).cgColor
        layer.cornerRadius = Self.height / 2
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: -3)
    }

    var isVisible: Bool { !layer.isHidden }
    /// Where the chip is, in the overlay view's coordinates.
    var frame: CGRect? { isVisible ? layer.frame : nil }

    /// Shows the chip against `selection`: below it, above it when there is
    /// no room or something in `avoiding` is in the way, inside it when the
    /// selection is as tall as the screen. Rectangles are in the overlay
    /// view's coordinates, origin bottom-left. With `keepingPosition` the
    /// chip stays where it is, so the button under the pointer is still
    /// there for the next click while the box moves away.
    func show(_ state: State, modeTitle: String, around selection: CGRect, in bounds: CGRect, avoiding: [CGRect], keepingPosition: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        canGrow = state.canGrow
        layer.sublayers = nil
        targets = []
        var x: CGFloat = 4

        // Smaller on the left, like a zoom control; then the arrows in the
        // order of the arrow keys on a keyboard.
        let buttons: [Target] = [.smaller, .larger, .move(.left), .move(.up), .move(.down), .move(.right)]
        for (i, target) in buttons.enumerated() {
            if i == 2 {
                x += 4
                let rule = CALayer()
                rule.backgroundColor = NSColor.white.withAlphaComponent(0.2).cgColor
                rule.frame = CGRect(x: x, y: 7, width: 1, height: Self.height - 14)
                layer.addSublayer(rule)
                x += 1 + 5
            }
            let button = CALayer()
            button.frame = CGRect(x: x, y: 3, width: Self.zoomWidth, height: Self.height - 6)
            button.cornerRadius = (Self.height - 6) / 2
            button.cornerCurve = .continuous
            let glyph = CAShapeLayer()
            glyph.frame = button.bounds
            glyph.path = Self.glyphPath(for: target, in: button.bounds)
            glyph.fillColor = nil
            glyph.strokeColor = NSColor.white.cgColor
            glyph.lineWidth = 1.5
            glyph.lineCap = .round
            glyph.lineJoin = .round
            glyph.contentsScale = scale
            button.addSublayer(glyph)
            layer.addSublayer(button)
            targets.append((target, button, CGRect(x: x - 1, y: 0, width: Self.zoomWidth + 2, height: Self.height)))
            x += Self.zoomWidth + 2
        }
        x += 4
        let rule = CALayer()
        rule.backgroundColor = NSColor.white.withAlphaComponent(0.2).cgColor
        rule.frame = CGRect(x: x, y: 7, width: 1, height: Self.height - 14)
        layer.addSublayer(rule)
        x += 1 + 5

        let label = makeText(modeTitle)
        let width = label.bounds.width + 18
        let button = CALayer()
        button.frame = CGRect(x: x, y: 3, width: width, height: Self.height - 6)
        button.cornerRadius = (Self.height - 6) / 2
        button.cornerCurve = .continuous
        label.frame.origin = CGPoint(x: 9, y: ((button.bounds.height - label.bounds.height) / 2).rounded())
        button.addSublayer(label)
        layer.addSublayer(button)
        targets.append((.mode, button, CGRect(x: x - 1, y: 0, width: width + 5, height: Self.height)))
        x += width
        let size = CGSize(width: ceil(x + 4), height: Self.height)
        applyHighlight()

        func frame(y: CGFloat) -> CGRect {
            let x = min(max(selection.midX - size.width / 2, bounds.minX + 6), bounds.maxX - size.width - 6)
            return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        }
        func fits(_ rect: CGRect) -> Bool {
            rect.minY >= bounds.minY + 6 && rect.maxY <= bounds.maxY - 6
                && !avoiding.contains { $0.intersects(rect.insetBy(dx: -6, dy: -6)) }
        }
        let below = frame(y: selection.minY - Self.gap - size.height)
        let above = frame(y: selection.maxY + Self.gap)
        // Inside, against the part of the selection that is on screen: a
        // selection as large as the screen reaches under the Dock and the
        // menu bar, where the chip would be lost.
        let visible = selection.intersection(bounds)
        let inner = visible.isNull || visible.isEmpty ? selection : visible
        let insideBottom = frame(y: inner.minY + 10)
        let insideTop = frame(y: inner.maxY - 10 - size.height)
        var chosen = [below, above, insideBottom, insideTop].first(where: fits) ?? insideTop
        if keepingPosition, isVisible {
            let x = min(max(layer.frame.minX, bounds.minX + 6), bounds.maxX - size.width - 6)
            chosen = CGRect(origin: CGPoint(x: x, y: layer.frame.minY), size: size)
        }

        let wasHidden = layer.isHidden
        layer.frame = chosen
        layer.shadowPath = CGPath(
            roundedRect: CGRect(origin: .zero, size: size),
            cornerWidth: Self.height / 2, cornerHeight: Self.height / 2, transform: nil
        )
        layer.isHidden = false
        // The gap is part of the chip for the pointer, so nothing under it
        // gets picked on the way over.
        hoverFrame = chosen.insetBy(dx: -4, dy: -(Self.gap + 2))
        if wasHidden {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.14
            layer.add(fade, forKey: "appear")
        }
    }

    func hide() {
        guard isVisible else { return }
        highlighted = nil
        hoverFrame = .null
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.isHidden = true
        CATransaction.commit()
    }

    /// True when `point` (overlay view coordinates) is on the chip or in the
    /// gap between it and the selection.
    func contains(_ point: CGPoint) -> Bool {
        isVisible && hoverFrame.contains(point)
    }

    /// The control under `point`, if any.
    func target(at point: CGPoint) -> Target? {
        guard isVisible, layer.frame.contains(point) else { return nil }
        let local = CGPoint(x: point.x - layer.frame.minX, y: point.y - layer.frame.minY)
        return targets.first { $0.frame.contains(local) }?.target
    }

    func setHighlighted(_ target: Target?) {
        guard target != highlighted else { return }
        highlighted = target
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyHighlight()
        CATransaction.commit()
    }

    private func applyHighlight() {
        for item in targets {
            let hovered = item.target == highlighted
            let enabled = item.target != .larger || canGrow
            item.layer.opacity = enabled ? 1 : 0.35
            let fill: CGFloat = !enabled ? 0 : hovered ? (item.target == .mode ? 0.26 : 0.18) : (item.target == .mode ? 0.12 : 0)
            item.layer.backgroundColor = NSColor.white.withAlphaComponent(fill).cgColor
        }
    }

    private func makeText(_ string: String) -> CATextLayer {
        let text = CATextLayer()
        let size = string.size(withAttributes: [.font: Self.font])
        text.string = string
        text.font = Self.font
        text.fontSize = Self.font.pointSize
        text.foregroundColor = NSColor.white.withAlphaComponent(0.94).cgColor
        text.alignmentMode = .center
        text.contentsScale = scale
        text.bounds = CGRect(x: 0, y: 0, width: ceil(size.width), height: ceil(size.height))
        text.anchorPoint = .zero
        return text
    }
}
