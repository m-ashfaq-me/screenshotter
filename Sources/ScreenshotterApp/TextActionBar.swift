import AppKit
import QuartzCore

/// The small bar that appears next to selected text in text mode, with the
/// things that can be done with it. Plain layers, like the rest of the
/// overlay; the overlay view does the hit testing and tells it what to show.
@MainActor
final class TextActionBar {
    enum Action: CaseIterable {
        case copy, copyAll

        var title: String {
            switch self {
            case .copy: return "Copy"
            case .copyAll: return "Copy All"
            }
        }
    }

    /// Add this to the overlay's layer tree.
    let layer = CALayer()

    private let scale: CGFloat
    private var buttons: [(action: Action, layer: CALayer, frame: CGRect)] = []
    private var highlighted: Action?
    private var copied: Action?
    private var copiedGeneration = 0
    private var placement: (actions: [Action], anchor: CGRect, beside: Bool, bounds: CGRect, avoiding: [CGRect])?

    private static let height: CGFloat = 32
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)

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

    /// Shows the bar with `actions`, just below `anchor` (the selected text,
    /// or the box when nothing is selected yet), or above it
    /// when there is no room or something in `avoiding` (the hint banner, the
    /// selection's chip) is in the way.
    /// All rectangles are in the overlay view's coordinates, origin bottom-left.
    ///
    /// With `beside`, the anchor is another control (the selection's chip)
    /// and the bar goes in the same row, to its right, or to its left when
    /// the screen ends there.
    func show(_ actions: [Action] = Action.allCases, near anchor: CGRect, beside: Bool = false, in bounds: CGRect, avoiding: [CGRect]) {
        let wasHidden = layer.isHidden
        placement = (actions, anchor, beside, bounds, avoiding)
        rebuild()
        guard wasHidden else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.12
        layer.add(fade, forKey: "appear")
    }

    func hide() {
        copiedGeneration += 1
        copied = nil
        highlighted = nil
        placement = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.isHidden = true
        CATransaction.commit()
    }

    /// The action under `point` (overlay view coordinates), if any.
    func action(at point: CGPoint) -> Action? {
        guard isVisible, layer.frame.contains(point) else { return nil }
        let local = CGPoint(x: point.x - layer.frame.minX, y: point.y - layer.frame.minY)
        return buttons.first { $0.frame.contains(local) }?.action
    }

    func setHighlighted(_ action: Action?) {
        guard action != highlighted else { return }
        highlighted = action
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for button in buttons {
            button.layer.backgroundColor = NSColor.white.withAlphaComponent(button.action == action ? 0.2 : 0).cgColor
        }
        CATransaction.commit()
    }

    /// Confirms a copy on the button that did it, for a moment.
    func flashCopied(_ action: Action) {
        copiedGeneration += 1
        let generation = copiedGeneration
        copied = action
        rebuild()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.copiedGeneration == generation else { return }
                self.copied = nil
                if self.isVisible { self.rebuild() }
            }
        }
    }

    private func rebuild() {
        guard let placement else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        layer.sublayers = nil
        buttons = []
        var x: CGFloat = 4
        for action in placement.actions {
            let done = copied == action
            let label = makeText(done ? "Copied" : action.title, color: done ? .systemGreen : NSColor.white.withAlphaComponent(0.94))
            // Sized for the longer of the two titles, so "Copied" does not
            // make the bar jump.
            let width = max(label.bounds.width, Self.width(of: action.title), Self.width(of: "Copied")) + 22
            let button = CALayer()
            button.frame = CGRect(x: x, y: 4, width: width, height: Self.height - 8)
            button.cornerRadius = (Self.height - 8) / 2
            button.cornerCurve = .continuous
            button.backgroundColor = NSColor.white.withAlphaComponent(action == highlighted ? 0.2 : 0).cgColor
            label.frame.origin = CGPoint(
                x: ((width - label.bounds.width) / 2).rounded(),
                y: ((button.bounds.height - label.bounds.height) / 2).rounded()
            )
            button.addSublayer(label)
            layer.addSublayer(button)
            buttons.append((action, button, button.frame.insetBy(dx: -2, dy: -4)))
            x += width + 2
        }
        let size = CGSize(width: ceil(x + 2), height: Self.height)

        let (_, anchor, beside, bounds, avoiding) = placement
        let gap: CGFloat = 8
        if beside {
            var x = anchor.maxX + 6
            if x + size.width > bounds.maxX - 6 { x = anchor.minX - 6 - size.width }
            layer.frame = CGRect(x: x.rounded(), y: (anchor.midY - size.height / 2).rounded(), width: size.width, height: size.height)
            layer.shadowPath = CGPath(
                roundedRect: CGRect(origin: .zero, size: size),
                cornerWidth: Self.height / 2, cornerHeight: Self.height / 2, transform: nil
            )
            layer.isHidden = false
            return
        }
        func frame(y: CGFloat) -> CGRect {
            let x = min(max(anchor.midX - size.width / 2, bounds.minX + 6), bounds.maxX - size.width - 6)
            return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        }
        func fits(_ rect: CGRect) -> Bool {
            rect.minY >= bounds.minY + 6 && rect.maxY <= bounds.maxY - 6 && !avoiding.contains { $0.intersects(rect.insetBy(dx: -6, dy: -6)) }
        }
        let below = frame(y: anchor.minY - gap - size.height)
        let above = frame(y: anchor.maxY + gap)
        // Last resort, for a selection as tall as the screen: inside it.
        let chosen = fits(below) ? below : fits(above) ? above : frame(y: anchor.minY + gap)
        layer.frame = chosen
        layer.shadowPath = CGPath(
            roundedRect: CGRect(origin: .zero, size: size),
            cornerWidth: Self.height / 2, cornerHeight: Self.height / 2, transform: nil
        )
        layer.isHidden = false
    }

    private static func width(of string: String) -> CGFloat {
        ceil(string.size(withAttributes: [.font: font]).width)
    }

    private func makeText(_ string: String, color: NSColor) -> CATextLayer {
        let text = CATextLayer()
        let size = string.size(withAttributes: [.font: Self.font])
        text.string = string
        text.font = Self.font
        text.fontSize = Self.font.pointSize
        text.foregroundColor = color.cgColor
        text.alignmentMode = .center
        text.contentsScale = scale
        text.bounds = CGRect(x: 0, y: 0, width: ceil(size.width), height: ceil(size.height))
        text.anchorPoint = .zero
        return text
    }
}
