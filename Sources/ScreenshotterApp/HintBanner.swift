import AppKit
import CoreImage
import QuartzCore

/// The hint at the bottom of the overlay, styled like the system's own HUDs:
/// a frosted dark capsule with a hairline edge, and each action shown as a
/// keycap or symbol followed by a short label. It stays up for the whole
/// capture and ends in a close button, which cancels the capture.
///
/// It is built from plain layers, not `NSVisualEffectView`, because the
/// overlay is a single layer tree showing a still image: the frosted look
/// comes from blurring the part of that image the capsule covers.
@MainActor
final class HintBanner {
    struct Item {
        enum Glyph {
            case key(String)        // a keyboard key, drawn as a keycap
            case symbol(String)     // an SF Symbol name
        }
        var glyph: Glyph
        var label: String
    }

    /// Add this to the overlay's layer tree.
    let layer = CALayer()

    private let clip = CALayer()
    private let blur = CALayer()
    private let tint = CALayer()
    private let content = CALayer()
    private let scale: CGFloat
    private var closeButton: CALayer?
    private var closeLocal: CGRect = .null

    /// The close button's click area in the overlay view's coordinates
    /// (origin bottom-left), or nil while the banner is hidden.
    var closeFrame: CGRect? {
        guard !layer.isHidden, !closeLocal.isNull else { return nil }
        return closeLocal.offsetBy(dx: layer.frame.minX, dy: layer.frame.minY)
    }

    /// Lights the close button up while the pointer is on it.
    func setCloseHighlighted(_ highlighted: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        closeButton?.backgroundColor = NSColor.white.withAlphaComponent(highlighted ? 0.34 : 0.17).cgColor
        CATransaction.commit()
    }

    private static let height: CGFloat = 36
    private static let labelFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let keyFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    init(scale: CGFloat) {
        self.scale = scale
        layer.isHidden = true
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: -4)

        clip.masksToBounds = true
        clip.cornerCurve = .continuous
        clip.borderWidth = 0.5
        clip.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        layer.addSublayer(clip)

        blur.contentsGravity = .resize
        clip.addSublayer(blur)
        // Dark enough for white text over any screen content.
        tint.backgroundColor = NSColor(white: 0.10, alpha: 0.72).cgColor
        clip.addSublayer(tint)
        clip.addSublayer(content)
    }

    /// Shows `items` centred near the bottom of `area`: the part of the
    /// overlay view (origin bottom-left) not covered by the Dock or the menu
    /// bar in the frozen frame. `image` is that frozen frame.
    func show(_ items: [Item], in area: CGRect, over image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        content.sublayers = nil
        var x: CGFloat = 14
        for (index, item) in items.enumerated() {
            if index > 0 { x += 18 }
            let glyph = makeGlyph(item.glyph)
            glyph.frame.origin = CGPoint(x: x, y: ((Self.height - glyph.bounds.height) / 2).rounded())
            content.addSublayer(glyph)
            x += glyph.bounds.width + 7

            let label = makeText(item.label, font: Self.labelFont, color: NSColor.white.withAlphaComponent(0.92))
            label.frame.origin = CGPoint(x: x, y: ((Self.height - label.bounds.height) / 2).rounded())
            content.addSublayer(label)
            x += label.bounds.width
        }
        // A hairline, then the close button.
        x += 12
        let rule = CALayer()
        rule.backgroundColor = NSColor.white.withAlphaComponent(0.2).cgColor
        rule.frame = CGRect(x: x, y: 9, width: 1, height: Self.height - 18)
        content.addSublayer(rule)
        x += 1 + 8
        let button = CALayer()
        button.frame = CGRect(x: x, y: (Self.height - 22) / 2, width: 22, height: 22)
        button.cornerRadius = 11
        button.backgroundColor = NSColor.white.withAlphaComponent(0.17).cgColor
        let cross = makeSymbol("xmark", pointSize: 10, weight: .bold)
        cross.frame.origin = CGPoint(x: ((22 - cross.bounds.width) / 2).rounded(), y: ((22 - cross.bounds.height) / 2).rounded())
        button.addSublayer(cross)
        content.addSublayer(button)
        closeButton = button
        // Generous: the whole end of the capsule, not just the circle.
        closeLocal = CGRect(x: x - 5, y: 0, width: 22 + 5 + 7, height: Self.height)
        x += 22
        let width = ceil(x + 7)

        // Clear of the Dock when there is one below; otherwise the same
        // distance from the screen edge as the system's own HUDs.
        let lift: CGFloat = area.minY > 0 ? 20 : 64
        let frame = CGRect(x: (area.midX - width / 2).rounded(), y: (area.minY + lift).rounded(), width: width, height: Self.height)
        let local = CGRect(origin: .zero, size: frame.size)
        layer.frame = frame
        layer.shadowPath = CGPath(roundedRect: local, cornerWidth: Self.height / 2, cornerHeight: Self.height / 2, transform: nil)
        clip.frame = local
        clip.cornerRadius = Self.height / 2
        blur.frame = local
        tint.frame = local
        content.frame = local
        blur.contents = Self.frosted(image, under: frame, scale: scale)

        let wasHidden = layer.isHidden || layer.opacity == 0
        layer.isHidden = false
        layer.opacity = 1
        CATransaction.commit()

        if wasHidden {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.2
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "appear")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let rise = CASpringAnimation(keyPath: "transform.translation.y")
                rise.fromValue = -8
                rise.toValue = 0
                rise.mass = 1
                rise.stiffness = 380
                rise.damping = 30
                rise.duration = rise.settlingDuration
                layer.add(rise, forKey: "rise")
            }
        }
    }

    // MARK: Pieces

    private func makeText(_ string: String, font: NSFont, color: NSColor) -> CATextLayer {
        let text = CATextLayer()
        let size = string.size(withAttributes: [.font: font])
        text.string = string
        text.font = font
        text.fontSize = font.pointSize
        text.foregroundColor = color.cgColor
        text.alignmentMode = .center
        text.contentsScale = scale
        text.bounds = CGRect(x: 0, y: 0, width: ceil(size.width), height: ceil(size.height))
        text.anchorPoint = .zero
        return text
    }

    private func makeGlyph(_ glyph: Item.Glyph) -> CALayer {
        switch glyph {
        case let .key(name):
            // A keycap: a lighter rounded square with the key's legend.
            let legend = makeText(name, font: Self.keyFont, color: .white)
            let cap = CALayer()
            let width = max(20, legend.bounds.width + 10)
            cap.bounds = CGRect(x: 0, y: 0, width: width, height: 20)
            cap.anchorPoint = .zero
            cap.cornerRadius = 5
            cap.cornerCurve = .continuous
            cap.backgroundColor = NSColor.white.withAlphaComponent(0.17).cgColor
            cap.borderWidth = 0.5
            cap.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
            legend.frame.origin = CGPoint(x: ((width - legend.bounds.width) / 2).rounded(), y: ((20 - legend.bounds.height) / 2).rounded())
            cap.addSublayer(legend)
            return cap
        case let .symbol(name):
            return makeSymbol(name, pointSize: 14, weight: .medium)
        }
    }

    private func makeSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight) -> CALayer {
        let holder = CALayer()
        holder.anchorPoint = .zero
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else {
            return holder
        }
        var rect = CGRect(origin: .zero, size: symbol.size)
        holder.bounds = rect
        // Template image used as a mask, so the symbol takes our colour.
        let mask = CALayer()
        mask.frame = rect
        mask.contentsScale = scale
        mask.contents = symbol.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: AffineTransform(scale: scale)])
        holder.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        holder.mask = mask
        return holder
    }

    /// The part of the frozen frame under the banner, blurred and saturated
    /// the way the system's materials treat what is behind them.
    private static func frosted(_ image: CGImage, under frame: CGRect, scale: CGFloat) -> CGImage? {
        let pixels = CGRect(
            x: frame.minX * scale, y: frame.minY * scale,   // Core Image is bottom-left too
            width: frame.width * scale, height: frame.height * scale
        ).integral
        let source = CIImage(cgImage: image)
        guard source.extent.contains(pixels) else { return nil }
        let blurred = source
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 18 * scale])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6])
            .cropped(to: pixels)
        return ciContext.createCGImage(blurred, from: pixels)
    }
}
