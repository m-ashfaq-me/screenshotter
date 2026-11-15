import CoreGraphics

/// A rectangle in whole pixels. `maxX` and `maxY` are exclusive.
public struct PixelBox: Equatable, Hashable, Sendable {
    public var minX: Int
    public var minY: Int
    public var maxX: Int
    public var maxY: Int

    public init(minX: Int, minY: Int, maxX: Int, maxY: Int) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }

    public var width: Int { maxX - minX }
    public var height: Int { maxY - minY }
    public var area: Int { width * height }
    public var rect: CGRect { CGRect(x: minX, y: minY, width: width, height: height) }

    public func scaled(by factor: Int) -> PixelBox {
        PixelBox(minX: minX * factor, minY: minY * factor, maxX: maxX * factor, maxY: maxY * factor)
    }
}

/// Finds the boxes that enclose a point by walking outward from it through an
/// edge map.
///
/// From the cursor, walk up, down, left and right. Every long straight edge
/// crossed on the way is a possible side of a box: an edge crossed going up is
/// a possible top, and so on. Four sides make a box when each one spans the
/// length of the box it would close. Walking further out finds the larger
/// boxes that enclose the smaller ones.
///
/// Not every combination is worth offering. In a list, any two separator lines
/// make a "box" of several rows, and nobody wants to select rows 3 to 7. A box
/// is kept when it is one of:
///
/// - **atomic** – no line crosses it from side to side (a cell, a row, a card);
/// - **closed** – lines cross it, but the sides they run between end at the
///   box's corners (a whole list, a card with a header divider);
/// - **maximal** – the largest box its pair of opposite sides can make (a
///   sidebar, the area beside it).
public enum OutwardWalk {

    public struct Options: Equatable, Sendable {
        /// Shortest straight run (map pixels) that counts as an edge. Short
        /// enough for the straight part of a small rounded button, long enough
        /// to ignore the strokes of body text.
        public var minRun = 8
        /// Holes this long in a run are bridged (dashes, anti-aliasing).
        public var maxGap = 2
        /// How many edges to remember in each direction before stopping.
        public var maxEdgesPerDirection = 24
        /// Runs of edge pixels thicker than this are texture, not an edge.
        public var maxEdgeThickness = 6
        /// Rounded corners shorten the straight part of a side. A side may fall
        /// short of each corner by this fraction of the box's shorter side...
        public var cornerFraction = 0.3
        /// ...but never less than this many map pixels...
        public var minCornerSlack = 3
        /// ...and never more than this many.
        public var maxCornerSlack = 20
        /// Boxes smaller than this (map pixels) are dropped.
        public var minBoxSide = 12
        /// A crossing line this close to a side is part of that side's border.
        public var crossingMargin = 8
        public var maxBoxes = 64

        public init() {}
    }

    /// One straight edge crossed by the walk. `position` is where a box side
    /// would sit; `low..<high` is how far the edge runs along the other axis.
    struct Edge: Equatable {
        var position: Int
        var low: Int
        var high: Int
    }

    struct Edges {
        var tops: [Edge]
        var bottoms: [Edge]
        var lefts: [Edge]
        var rights: [Edge]
    }

    /// Boxes enclosing the map pixel (`x`, `y`), in map pixels, ascending by area.
    public static func boxes(in map: EdgeMap, x: Int, y: Int, options: Options = Options()) -> [PixelBox] {
        guard x >= 0, y >= 0, x < map.width, y < map.height else { return [] }
        let edges = findEdges(in: map, x: x, y: y, options: options)
        return formBoxes(from: edges, options: options)
    }

    // MARK: - Finding edges

    static func findEdges(in map: EdgeMap, x: Int, y: Int, options: Options) -> Edges {
        let w = map.width
        let h = map.height

        let (ups, downs) = map.horizontal.withUnsafeBufferPointer { buffer -> ([Edge], [Edge]) in
            let p = buffer.baseAddress!
            return (
                scan(p, lineCount: h, lineLength: w, lineStride: w, alongStride: 1, from: y, cursor: x, step: -1, options: options),
                scan(p, lineCount: h, lineLength: w, lineStride: w, alongStride: 1, from: y + 1, cursor: x, step: 1, options: options)
            )
        }
        let (leftward, rightward) = map.vertical.withUnsafeBufferPointer { buffer -> ([Edge], [Edge]) in
            let p = buffer.baseAddress!
            return (
                scan(p, lineCount: w, lineLength: h, lineStride: 1, alongStride: w, from: x, cursor: y, step: -1, options: options),
                scan(p, lineCount: w, lineLength: h, lineStride: 1, alongStride: w, from: x + 1, cursor: y, step: 1, options: options)
            )
        }

        // The borders of the image are sides too: a window flush against the
        // screen edge has no pixels beyond it to differ from.
        var tops = ups.filter { $0.position <= y }
        if !tops.contains(where: { $0.position == 0 }) { tops.append(Edge(position: 0, low: 0, high: w)) }
        var bottoms = downs
        if !bottoms.contains(where: { $0.position == h }) { bottoms.append(Edge(position: h, low: 0, high: w)) }
        var lefts = leftward.filter { $0.position <= x }
        if !lefts.contains(where: { $0.position == 0 }) { lefts.append(Edge(position: 0, low: 0, high: h)) }
        var rights = rightward
        if !rights.contains(where: { $0.position == w }) { rights.append(Edge(position: w, low: 0, high: h)) }

        return Edges(tops: tops, bottoms: bottoms, lefts: lefts, rights: rights)
    }

    /// Walks line by line away from the cursor and returns the edges crossed,
    /// nearest first.
    ///
    /// For horizontal edges a "line" is a row and "along" is x; for vertical
    /// edges a line is a column and along is y. The gradient is a central
    /// difference, so a brightness step shows up on the two lines either side
    /// of it and a one-pixel border shows up on the lines before and after it.
    /// Adjacent hits are grouped and reported as one edge whose `position` is
    /// the outer boundary of the box it would close, border included.
    private static func scan(
        _ p: UnsafePointer<UInt8>,
        lineCount: Int, lineLength: Int, lineStride: Int, alongStride: Int,
        from start: Int, cursor: Int, step: Int, options: Options
    ) -> [Edge] {
        var result: [Edge] = []
        var groupOpen = false
        var groupFirst = 0, groupLast = 0, groupLow = 0, groupHigh = 0
        var missed = 0

        func closeGroup() {
            guard groupOpen else { return }
            groupOpen = false
            guard abs(groupLast - groupFirst) + 1 <= options.maxEdgeThickness else { return }
            // Walking toward smaller coordinates the box starts one past the
            // outermost hit; walking toward larger ones it ends on it.
            let position = step < 0 ? groupLast + 1 : groupLast
            result.append(Edge(position: position, low: groupLow, high: groupHigh))
        }

        var line = start
        while line >= 0, line < lineCount, result.count < options.maxEdgesPerDirection {
            let base = p + line * lineStride

            // An edge pixel at the cursor's position on this line, or within a
            // gap's distance of it.
            var seed = -1
            if base[cursor * alongStride] != 0 {
                seed = cursor
            } else if options.maxGap > 0 {
                for offset in 1...options.maxGap {
                    if cursor - offset >= 0, base[(cursor - offset) * alongStride] != 0 { seed = cursor - offset; break }
                    if cursor + offset < lineLength, base[(cursor + offset) * alongStride] != 0 { seed = cursor + offset; break }
                }
            }

            var hit = false
            if seed >= 0 {
                var low = seed
                var high = seed
                var gap = 0
                var i = seed - 1
                while i >= 0 {
                    if base[i * alongStride] != 0 { low = i; gap = 0 } else { gap += 1; if gap > options.maxGap { break } }
                    i -= 1
                }
                gap = 0
                i = seed + 1
                while i < lineLength {
                    if base[i * alongStride] != 0 { high = i; gap = 0 } else { gap += 1; if gap > options.maxGap { break } }
                    i += 1
                }
                if high - low + 1 >= options.minRun {
                    hit = true
                    if groupOpen {
                        groupLast = line
                        groupLow = min(groupLow, low)
                        groupHigh = max(groupHigh, high + 1)
                    } else {
                        groupOpen = true
                        groupFirst = line
                        groupLast = line
                        groupLow = low
                        groupHigh = high + 1
                    }
                }
            }

            if hit {
                missed = 0
            } else if groupOpen {
                missed += 1
                if missed > 1 { closeGroup() }
            }
            line += step
        }
        closeGroup()
        return result
    }

    // MARK: - Forming boxes

    static func formBoxes(from edges: Edges, options: Options) -> [PixelBox] {
        struct Proposal: Hashable {
            var top: Int, bottom: Int, left: Int, right: Int   // indices into the edge lists
            var maximalAcross: Bool   // largest box for its left/right pair
            var maximalDown: Bool     // largest box for its top/bottom pair
        }

        let tops = edges.tops, bottoms = edges.bottoms, lefts = edges.lefts, rights = edges.rights
        let loose = options.maxCornerSlack

        func covers(_ edge: Edge, _ from: Int, _ to: Int, _ slack: Int) -> Bool {
            edge.low <= from + slack && edge.high >= to - slack
        }
        func endsAt(_ edge: Edge, _ from: Int, _ to: Int, _ slack: Int) -> Bool {
            covers(edge, from, to, slack) && edge.low >= from - slack && edge.high <= to + slack
        }

        var proposals = Set<Proposal>()

        // For every left/right pair: the nearest and the farthest top and
        // bottom that both sides reach and that span the gap between them.
        for (li, left) in lefts.enumerated() {
            for (ri, right) in rights.enumerated() {
                let l = left.position, r = right.position
                guard r - l >= options.minBoxSide else { continue }
                let reachUp = max(left.low, right.low) - loose
                let reachDown = min(left.high, right.high) + loose
                var firstTop = -1, lastTop = -1
                for (ti, top) in tops.enumerated() where top.position >= reachUp && covers(top, l, r, loose) {
                    if firstTop < 0 { firstTop = ti }
                    lastTop = ti
                }
                guard firstTop >= 0 else { continue }
                var firstBottom = -1, lastBottom = -1
                for (bi, bottom) in bottoms.enumerated() where bottom.position <= reachDown && covers(bottom, l, r, loose) {
                    if firstBottom < 0 { firstBottom = bi }
                    lastBottom = bi
                }
                guard firstBottom >= 0 else { continue }
                proposals.insert(Proposal(top: firstTop, bottom: firstBottom, left: li, right: ri, maximalAcross: false, maximalDown: false))
                proposals.insert(Proposal(top: lastTop, bottom: lastBottom, left: li, right: ri, maximalAcross: true, maximalDown: false))
            }
        }

        // And the same for every top/bottom pair.
        for (ti, top) in tops.enumerated() {
            for (bi, bottom) in bottoms.enumerated() {
                let t = top.position, b = bottom.position
                guard b - t >= options.minBoxSide else { continue }
                let reachLeft = max(top.low, bottom.low) - loose
                let reachRight = min(top.high, bottom.high) + loose
                var firstLeft = -1, lastLeft = -1
                for (li, left) in lefts.enumerated() where left.position >= reachLeft && covers(left, t, b, loose) {
                    if firstLeft < 0 { firstLeft = li }
                    lastLeft = li
                }
                guard firstLeft >= 0 else { continue }
                var firstRight = -1, lastRight = -1
                for (ri, right) in rights.enumerated() where right.position <= reachRight && covers(right, t, b, loose) {
                    if firstRight < 0 { firstRight = ri }
                    lastRight = ri
                }
                guard firstRight >= 0 else { continue }
                proposals.insert(Proposal(top: ti, bottom: bi, left: firstLeft, right: firstRight, maximalAcross: false, maximalDown: false))
                proposals.insert(Proposal(top: ti, bottom: bi, left: lastLeft, right: lastRight, maximalAcross: false, maximalDown: true))
            }
        }

        var kept = Set<PixelBox>()
        for proposal in proposals {
            let top = tops[proposal.top], bottom = bottoms[proposal.bottom]
            let left = lefts[proposal.left], right = rights[proposal.right]
            let t = top.position, b = bottom.position, l = left.position, r = right.position
            let width = r - l, height = b - t
            guard width >= options.minBoxSide, height >= options.minBoxSide else { continue }

            let slack = min(options.maxCornerSlack, max(options.minCornerSlack, Int(options.cornerFraction * Double(min(width, height)))))
            guard covers(top, l, r, slack), covers(bottom, l, r, slack),
                  covers(left, t, b, slack), covers(right, t, b, slack)
            else { continue }

            let margin = options.crossingMargin
            let crossedSideToSide =
                tops.contains { $0.position >= t + margin && $0.position <= b - margin && covers($0, l, r, slack) } ||
                bottoms.contains { $0.position >= t + margin && $0.position <= b - margin && covers($0, l, r, slack) }
            let crossedTopToBottom =
                lefts.contains { $0.position >= l + margin && $0.position <= r - margin && covers($0, t, b, slack) } ||
                rights.contains { $0.position >= l + margin && $0.position <= r - margin && covers($0, t, b, slack) }
            let sidesEnd = endsAt(left, t, b, slack) && endsAt(right, t, b, slack)
            let capsEnd = endsAt(top, l, r, slack) && endsAt(bottom, l, r, slack)

            // A box crossed by lines whose supporting sides carry on past it is
            // a run of siblings (rows 3 to 7), not a thing in itself.
            let siblingRun = (crossedSideToSide && !sidesEnd) || (crossedTopToBottom && !capsEnd)
            let maximal = (proposal.maximalAcross && !crossedTopToBottom) || (proposal.maximalDown && !crossedSideToSide)
            guard !siblingRun || maximal else { continue }

            kept.insert(PixelBox(minX: l, minY: t, maxX: r, maxY: b))
        }

        let sorted = kept.sorted {
            if $0.area != $1.area { return $0.area < $1.area }
            if $0.minY != $1.minY { return $0.minY < $1.minY }
            return $0.minX < $1.minX
        }
        return Array(sorted.prefix(options.maxBoxes))
    }
}
