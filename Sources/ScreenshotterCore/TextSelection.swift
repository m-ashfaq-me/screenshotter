import CoreGraphics
import Foundation

/// One recognised line of text and its words, left to right. Coordinates have
/// their origin top-left; any unit works as long as it is used throughout.
public struct TextLine: Equatable, Sendable {
    public var rect: CGRect
    public var words: [TextFragment]

    public init(rect: CGRect, words: [TextFragment]) {
        self.rect = rect
        self.words = words
    }

    public var text: String { words.map(\.text).joined(separator: " ") }
}

/// Selecting text on an image by dragging, the way it works in a document:
/// from the word where the drag began to the word where it is now, taking
/// whole lines in between. Lines that belong to another column (a sidebar
/// next to the text being selected) are left out.
public enum TextSelection {
    public struct Position: Equatable, Sendable {
        public var line: Int
        public var word: Int

        public init(line: Int, word: Int) {
            self.line = line
            self.word = word
        }
    }

    /// Selected words: line index to a range of word indices in that line.
    public typealias Ranges = [Int: ClosedRange<Int>]

    /// The word nearest to `point`. `nil` when there is no text at all, or
    /// none within `maxDistance`.
    public static func position(at point: CGPoint, in lines: [TextLine], maxDistance: CGFloat = .infinity) -> Position? {
        // Vertical distance counts four times as much as horizontal: a point
        // out in the margin belongs to the line it is level with, not to a
        // longer line above or below that happens to reach closer.
        var best: (line: Int, score: CGFloat)?
        for (index, line) in lines.enumerated() where !line.words.isEmpty {
            let score = Self.distance(from: point, to: line.rect, verticalWeight: 4)
            if score < (best?.score ?? .infinity) { best = (index, score) }
        }
        guard let best, Self.distance(from: point, to: lines[best.line].rect) <= maxDistance else { return nil }
        let words = lines[best.line].words
        var word = 0
        var nearest = CGFloat.infinity
        for (index, candidate) in words.enumerated() {
            let gap = max(candidate.rect.minX - point.x, point.x - candidate.rect.maxX, 0)
            if gap < nearest {
                nearest = gap
                word = index
            }
        }
        return Position(line: best.line, word: word)
    }

    /// Everything between two points, in reading order.
    public static func select(_ lines: [TextLine], from start: CGPoint, to end: CGPoint) -> Ranges {
        guard let a = position(at: start, in: lines), let b = position(at: end, in: lines) else { return [:] }
        return select(lines, from: a, to: b)
    }

    public static func select(_ lines: [TextLine], from a: Position, to b: Position) -> Ranges {
        guard lines.indices.contains(a.line), lines.indices.contains(b.line),
              !lines[a.line].words.isEmpty, !lines[b.line].words.isEmpty
        else { return [:] }
        if a.line == b.line {
            return [a.line: min(a.word, b.word)...max(a.word, b.word)]
        }
        let (first, last) = isBefore(lines[a.line], lines[b.line]) ? (a, b) : (b, a)
        var ranges: Ranges = [
            first.line: first.word...(lines[first.line].words.count - 1),
            last.line: 0...last.word,
        ]

        // Lines in between join when they sit in the same column: they overlap
        // the selected lines horizontally, give or take an indent. The column
        // grows as lines join, so repeat until nothing changes.
        let heights = lines.map(\.rect.height).sorted()
        let margin = 2.5 * (heights.isEmpty ? 0 : heights[heights.count / 2])
        var minX = min(lines[first.line].rect.minX, lines[last.line].rect.minX)
        var maxX = max(lines[first.line].rect.maxX, lines[last.line].rect.maxX)
        let between = lines.indices.filter { index in
            index != first.line && index != last.line && !lines[index].words.isEmpty
                && isBefore(lines[first.line], lines[index]) && isBefore(lines[index], lines[last.line])
        }
        var changed = true
        while changed {
            changed = false
            for index in between where ranges[index] == nil {
                let rect = lines[index].rect
                if rect.maxX >= minX - margin, rect.minX <= maxX + margin {
                    ranges[index] = 0...(lines[index].words.count - 1)
                    minX = min(minX, rect.minX)
                    maxX = max(maxX, rect.maxX)
                    changed = true
                }
            }
        }
        return ranges
    }

    /// The selected words as plain text, laid out like the original.
    public static func text(of ranges: Ranges, in lines: [TextLine]) -> String {
        var pieces: [(fragment: TextFragment, startsMidLine: Bool)] = []
        for (index, range) in ranges where lines.indices.contains(index) {
            let words = lines[index].words
            guard !words.isEmpty else { continue }
            let clamped = max(0, range.lowerBound)...min(words.count - 1, range.upperBound)
            let chosen = words[clamped]
            let rect = chosen.dropFirst().reduce(chosen[clamped.lowerBound].rect) { $0.union($1.rect) }
            pieces.append((TextFragment(text: chosen.map(\.text).joined(separator: " "), rect: rect), clamped.lowerBound > 0))
        }
        guard !pieces.isEmpty else { return "" }

        // A selection that starts in the middle of a line must not turn the
        // skipped words into indentation: pull that piece back to the margin.
        let fullLineLeft = pieces.filter { !$0.startsMidLine }.map(\.fragment.rect.minX).min()
        let fragments = pieces.map { piece -> TextFragment in
            guard piece.startsMidLine, let left = fullLineLeft, left < piece.fragment.rect.minX else { return piece.fragment }
            var fragment = piece.fragment
            fragment.rect.origin.x = left
            return fragment
        }
        return TextLayout.compose(fragments)
    }

    /// The area to highlight for each selected line: from its first selected
    /// word to its last.
    public static func highlightRects(of ranges: Ranges, in lines: [TextLine]) -> [CGRect] {
        ranges.compactMap { index, range in
            guard lines.indices.contains(index), !lines[index].words.isEmpty else { return nil }
            let words = lines[index].words
            let clamped = max(0, range.lowerBound)...min(words.count - 1, range.upperBound)
            let span = words[clamped].dropFirst().reduce(words[clamped.lowerBound].rect) { $0.union($1.rect) }
            // Full line height, so neighbouring words line up into one bar.
            return CGRect(x: span.minX, y: lines[index].rect.minY, width: span.width, height: lines[index].rect.height)
        }
    }

    // MARK: Reading order

    /// Top to bottom; left to right for lines that share a row.
    static func isBefore(_ a: TextLine, _ b: TextLine) -> Bool {
        let tolerance = 0.5 * min(a.rect.height, b.rect.height)
        if abs(a.rect.midY - b.rect.midY) < tolerance { return a.rect.minX < b.rect.minX }
        return a.rect.midY < b.rect.midY
    }

    private static func distance(from point: CGPoint, to rect: CGRect, verticalWeight: CGFloat = 1) -> CGFloat {
        let dx = max(rect.minX - point.x, point.x - rect.maxX, 0)
        let dy = max(rect.minY - point.y, point.y - rect.maxY, 0)
        return hypot(dx, dy * verticalWeight)
    }
}
