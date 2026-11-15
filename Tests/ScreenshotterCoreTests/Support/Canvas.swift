import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws test images with a top-left origin, in pixels, so the numbers in a
/// test are the numbers in the image.
enum Canvas {
    static func image(width: Int, height: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: bitmapInfo
        )!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        draw(context)
        return context.makeImage()!
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func readPNG(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

extension CGContext {
    func setFill(hex: UInt32) {
        setFillColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    func fill(_ rect: CGRect, hex: UInt32) {
        setFill(hex: hex)
        fill(rect)
    }

    func fillRounded(_ rect: CGRect, radius: CGFloat, hex: UInt32) {
        setFill(hex: hex)
        addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        fillPath()
    }

    /// A filled box with a border drawn inside its bounds.
    func box(_ rect: CGRect, fill: UInt32, border: UInt32, borderWidth: CGFloat, radius: CGFloat = 0) {
        if radius > 0 {
            fillRounded(rect, radius: radius, hex: border)
            fillRounded(rect.insetBy(dx: borderWidth, dy: borderWidth), radius: max(0, radius - borderWidth), hex: fill)
        } else {
            self.fill(rect, hex: border)
            self.fill(rect.insetBy(dx: borderWidth, dy: borderWidth), hex: fill)
        }
    }

    /// Short dark dashes that look like lines of text to an edge detector.
    func textBlock(in rect: CGRect, hex: UInt32, lineHeight: CGFloat = 12, lineSpacing: CGFloat = 28, seed: UInt64) {
        guard !rect.isNull, !rect.isInfinite, rect.width > 0, rect.height > 0 else { return }
        var random = Lehmer(seed: seed)
        setFill(hex: hex)
        var y = rect.minY
        while y + lineHeight <= rect.maxY {
            var x = rect.minX
            let lineEnd = rect.minX + rect.width * CGFloat(60 + random.next(40)) / 100
            while x < lineEnd {
                let word = CGFloat(4 + 2 * random.next(5))
                guard x + word <= rect.maxX else { break }
                fill(CGRect(x: x, y: y, width: word, height: lineHeight))
                x += word + 6
            }
            y += lineSpacing
        }
    }
}

/// Small deterministic generator so fixtures are identical on every run.
struct Lehmer {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 2862933555777941757 &+ 3037000493 }
    mutating func next(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(bound))
    }
}
