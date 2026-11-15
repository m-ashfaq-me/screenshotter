import AppKit
import ScreenshotterCore
import Vision

/// Finds the text in an image with the Vision framework, on this Mac. The
/// layout (line breaks, blank lines, indentation) is rebuilt by `TextLayout`.
enum TextRecognizer {
    static func recognize(png: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return recognize(image: image)
    }

    /// The first request a newly built app makes can take most of a minute
    /// while the system prepares its text model; later ones take a fraction
    /// of a second. Paying that at launch keeps the first use of text mode quick.
    static func prewarm() {
        DispatchQueue.global(qos: .utility).async {
            let size = 64
            guard let context = CGContext(
                data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
            ) else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
            guard let image = context.makeImage() else { return }
            _ = recognize(image: image, upscale: false)
        }
    }

    /// The whole image as laid-out plain text.
    static func recognize(image: CGImage, upscale: Bool = true) -> String? {
        let size = CGSize(width: image.width, height: image.height)
        guard let lines = lines(in: image, size: size, upscale: upscale) else { return nil }
        return TextLayout.compose(lines.map { TextFragment(text: $0.text, rect: $0.rect) })
    }

    /// Every line of text in the image with a box for each word, in a
    /// coordinate space of `size` with its origin top-left. Pass the display's
    /// size in points to get boxes that can be drawn over the overlay.
    /// `nil` means recognition failed; an empty list means there is no text.
    static func lines(in original: CGImage, size: CGSize, upscale: Bool = true) -> [TextLine]? {
        let started = CFAbsoluteTimeGetCurrent()
        // Vision misses short lines such as a lone "}" at screen sizes.
        // Doubling the image first recovers most of them. Boxes come back as
        // fractions of the image, so nothing else has to change.
        let image = upscale ? (enlarged(original) ?? original) : original

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // Not `automaticallyDetectsLanguage`: it adds a long delay and screen
        // text is short. Use the languages the user reads instead.
        request.recognitionLanguages = languages(for: request)
        // No lower limit on text size: a full screen has small UI text.
        request.minimumTextHeight = 0

        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            Log.info("text recognition failed: \(error.localizedDescription)")
            return nil
        }

        // Vision reports boxes as fractions of the image, origin bottom-left.
        func rect(_ box: CGRect) -> CGRect {
            CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height, width: box.width * size.width, height: box.height * size.height)
        }
        let lines: [TextLine] = (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let lineRect = rect(observation.boundingBox)
            let string = candidate.string
            let parts = string.split(whereSeparator: \.isWhitespace)
            guard !parts.isEmpty else { return nil }
            let words: [TextFragment] = parts.map { part in
                let range = part.startIndex..<part.endIndex
                if let box = try? candidate.boundingBox(for: range)?.boundingBox, box.width > 0 {
                    return TextFragment(text: tidy(String(part)), rect: rect(box))
                }
                // No box for this word: place it by its share of the line.
                let total = CGFloat(max(1, string.count))
                let start = CGFloat(string.distance(from: string.startIndex, to: part.startIndex)) / total
                let length = CGFloat(part.count) / total
                return TextFragment(text: tidy(String(part)), rect: CGRect(
                    x: lineRect.minX + start * lineRect.width, y: lineRect.minY,
                    width: length * lineRect.width, height: lineRect.height
                ))
            }
            return TextLine(rect: lineRect, words: words)
        }
        Log.info("text recognition: \(lines.count) lines, \(Log.milliseconds(since: started))")
        return lines
    }

    /// Vision reads ">" and "<" in code as single guillemets.
    private static func tidy(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{203A}", with: ">").replacingOccurrences(of: "\u{2039}", with: "<")
    }

    private static func languages(for request: VNRecognizeTextRequest) -> [String] {
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        var chosen: [String] = []
        for preferred in Locale.preferredLanguages {
            let code = preferred.split(separator: "-").first.map(String.init) ?? preferred
            if let match = supported.first(where: { $0 == preferred }) ?? supported.first(where: { $0.hasPrefix(code + "-") }),
               !chosen.contains(match) {
                chosen.append(match)
            }
        }
        if !chosen.contains("en-US") { chosen.append("en-US") }
        return chosen
    }

    private static func enlarged(_ image: CGImage) -> CGImage? {
        let factor = 2
        let width = image.width * factor, height = image.height * factor
        guard max(width, height) <= 8000,
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              )
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
