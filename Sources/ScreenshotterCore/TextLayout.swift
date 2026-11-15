import CoreGraphics
import Foundation

/// A piece of recognised text and where it sits in the image.
public struct TextFragment: Equatable, Sendable {
    public var text: String
    /// Image coordinates, origin top-left. The unit does not matter as long as
    /// every fragment uses the same one.
    public var rect: CGRect

    public init(text: String, rect: CGRect) {
        self.text = text
        self.rect = rect
    }
}

/// Turns text fragments scattered over an image back into plain text that
/// reads like the original: one line per visual line, blank lines where the
/// image has vertical gaps, leading spaces for indentation, and a tab between
/// pieces that sit far apart on the same line (table columns).
public enum TextLayout {
    public struct Options: Sendable {
        /// Two fragments share a line when their vertical centres are closer
        /// than this fraction of the smaller fragment's height.
        public var sameLineTolerance: CGFloat = 0.5
        /// A horizontal gap wider than this many characters becomes a tab.
        public var columnGap: CGFloat = 2.5
        /// A line pitch larger than this many normal pitches leaves a blank line.
        public var paragraphGap: CGFloat = 1.6
        public var maxBlankLines = 2
        /// Indents smaller than this many characters are treated as noise.
        public var minIndent: CGFloat = 1.5
        public var maxIndent = 80

        public init() {}
    }

    public static func compose(_ fragments: [TextFragment], options: Options = Options()) -> String {
        let fragments = fragments.filter { !$0.text.isEmpty && $0.rect.width > 0 && $0.rect.height > 0 }
        guard !fragments.isEmpty else { return "" }

        // 1. Group into visual lines, top to bottom.
        var rows: [[TextFragment]] = []
        for fragment in fragments.sorted(by: { $0.rect.midY < $1.rect.midY }) {
            if let last = rows.indices.last {
                let row = rows[last]
                let rowMidY = row.map(\.rect.midY).reduce(0, +) / CGFloat(row.count)
                let rowHeight = row.map(\.rect.height).min() ?? fragment.rect.height
                let overlapsHorizontally = row.contains { $0.rect.insetBy(dx: 1, dy: 0).intersects(CGRect(x: fragment.rect.minX, y: $0.rect.minY, width: fragment.rect.width, height: $0.rect.height)) }
                if abs(fragment.rect.midY - rowMidY) < options.sameLineTolerance * min(rowHeight, fragment.rect.height), !overlapsHorizontally {
                    rows[last].append(fragment)
                    continue
                }
            }
            rows.append([fragment])
        }
        for index in rows.indices { rows[index].sort { $0.rect.minX < $1.rect.minX } }

        // 2. Scales taken from the text itself.
        let characterWidth = max(0.5, median(fragments.map { $0.rect.width / CGFloat(max(1, $0.text.count)) }))
        let lineHeight = median(fragments.map(\.rect.height))
        let rowMidYs = rows.map { row in row.map(\.rect.midY).reduce(0, +) / CGFloat(row.count) }
        let pitches = zip(rowMidYs.dropFirst(), rowMidYs).map { $0 - $1 }
        // The usual distance between lines: the lower quartile, so that a text
        // made mostly of spaced-out paragraphs does not hide its own gaps.
        let pitch = max(lineHeight, pitches.isEmpty ? lineHeight : percentile(pitches, 0.25))

        let left = rows.compactMap { $0.first?.rect.minX }.min() ?? 0
        let right = rows.compactMap { $0.last?.rect.maxX }.max() ?? 0
        let centre = (left + right) / 2

        // 3. Write the lines out.
        var lines: [String] = []
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let distance = rowMidYs[index] - rowMidYs[index - 1]
                if distance > options.paragraphGap * pitch {
                    let blanks = min(options.maxBlankLines, max(1, Int((distance / pitch).rounded()) - 1))
                    lines.append(contentsOf: Array(repeating: "", count: blanks))
                }
            }

            var line = ""
            let rowLeft = row[0].rect.minX
            let rowRight = row[row.count - 1].rect.maxX
            let indent = (rowLeft - left) / characterWidth
            // A line centred in the block (a heading, a caption) is not indented.
            let isCentred = abs((rowLeft + rowRight) / 2 - centre) < 1.5 * characterWidth
            if indent >= options.minIndent, !isCentred {
                line = String(repeating: " ", count: min(options.maxIndent, Int(indent.rounded())))
            }
            for (position, fragment) in row.enumerated() {
                if position > 0 {
                    let gap = fragment.rect.minX - row[position - 1].rect.maxX
                    line += gap > options.columnGap * characterWidth ? "\t" : " "
                }
                line += fragment.text
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    private static func median(_ values: [CGFloat]) -> CGFloat { percentile(values, 0.5) }

    private static func percentile(_ values: [CGFloat], _ fraction: CGFloat) -> CGFloat {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let index = Int((CGFloat(sorted.count - 1) * fraction).rounded())
        return sorted[min(sorted.count - 1, max(0, index))]
    }
}
