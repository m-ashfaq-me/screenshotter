import CoreGraphics

/// Tunable rules for the pool. The defaults are the plan's starting values.
public struct PoolRules: Equatable, Sendable {
    /// Rectangles narrower or shorter than this (points) are discarded.
    public var minSide: CGFloat = 12
    /// Two rectangles overlapping more than this (intersection over union) are
    /// treated as the same thing.
    public var mergeIoU: CGFloat = 0.85
    /// The whole display only merges with a rectangle that is practically the
    /// same (a full-screen window). Otherwise a maximized window, which covers
    /// about 97% of the screen, would swallow it and a full-screen capture
    /// with the menu bar could never be selected.
    public var displayMergeIoU: CGFloat = 0.99
    /// A scroll step must change the area by at least this fraction.
    public var minStepChange: CGFloat = 0.30

    public init() {}
}

public enum StepDirection: Sendable {
    case larger, smaller
}

/// The "size dial": every rectangle that contains the cursor, from every
/// source, deduplicated and sorted by area. Scrolling walks the list in steps
/// that each make a visible difference in size.
public struct CandidatePool: Equatable, Sendable {
    /// Ascending by area. Every rectangle contains the cursor.
    public let candidates: [Candidate]
    public let rules: PoolRules

    /// - Parameters:
    ///   - raw: rectangles from all sources, global points, any order.
    ///   - cursor: global point. Rectangles not containing it are dropped.
    ///   - bounds: every rectangle is clipped to this (the display under the
    ///     cursor) before any other rule applies.
    public init(_ raw: [Candidate], cursor: CGPoint, bounds: CGRect? = nil, rules: PoolRules = PoolRules()) {
        self.rules = rules

        var usable: [Candidate] = []
        usable.reserveCapacity(raw.count)
        for var candidate in raw {
            var rect = candidate.rect.standardized
            guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { continue }
            if let bounds { rect = rect.intersection(bounds) }
            guard !rect.isNull,
                  rect.width >= rules.minSide, rect.height >= rules.minSide,
                  rect.contains(cursor)
            else { continue }
            candidate.rect = rect
            usable.append(candidate)
        }
        usable.sort(by: Self.ascending)

        var clusters: [Cluster] = []
        for candidate in usable {
            var best: (index: Int, overlap: CGFloat)?
            for (i, cluster) in clusters.enumerated() {
                let overlap = Self.iou(cluster.candidate.rect, candidate.rect)
                let involvesDisplay = cluster.candidate.sources.contains(.display) || candidate.sources.contains(.display)
                let required = involvesDisplay ? max(rules.mergeIoU, rules.displayMergeIoU) : rules.mergeIoU
                if overlap > required, overlap > (best?.overlap ?? 0) {
                    best = (i, overlap)
                }
            }
            if let best {
                clusters[best.index].absorb(candidate)
            } else {
                clusters.append(Cluster(candidate))
            }
        }
        candidates = clusters.map(\.candidate).sorted(by: Self.ascending)
    }

    public var isEmpty: Bool { candidates.isEmpty }

    /// Where the selection starts when the cursor lands somewhere new.
    ///
    /// The plan's rule is: the smallest candidate confirmed by two sources, else
    /// the smallest accessibility candidate, else the window. Two refinements:
    ///
    /// - The window itself is almost always "confirmed by two sources", because
    ///   the accessibility tree's window element has the same frame as the
    ///   window list entry. Counting it would make the window the starting
    ///   point nearly everywhere, so window and display rectangles are left out
    ///   of the first two rules.
    /// - When accessibility gives nothing below the window (canvas apps, apps
    ///   with no tree, permission missing), the smallest visual box is a better
    ///   start than the whole window.
    public var initialIndex: Int? {
        guard !candidates.isEmpty else { return nil }
        let structural: CandidateSource = [.window, .display]
        func isElement(_ c: Candidate) -> Bool { c.sources.isDisjoint(with: structural) }

        if let i = candidates.firstIndex(where: { isElement($0) && $0.sources.confirmationCount >= 2 }) {
            return i
        }
        if let i = candidates.firstIndex(where: { isElement($0) && $0.sources.contains(.accessibility) }) {
            return i
        }
        if let i = candidates.firstIndex(where: { isElement($0) && $0.sources.contains(.visual) }) {
            return i
        }
        if let i = candidates.firstIndex(where: { $0.sources.contains(.window) }) {
            return i
        }
        return candidates.count - 1
    }

    /// The next stop on the dial. Candidates whose area differs from the
    /// current one by less than `minStepChange` are skipped. The two ends of
    /// the list are always reachable, so the full display can always be
    /// selected even when the window nearly fills it.
    public func step(from index: Int, _ direction: StepDirection) -> Int {
        guard candidates.indices.contains(index) else { return initialIndex ?? 0 }
        let area = candidates[index].area
        switch direction {
        case .larger:
            let target = area * (1 + rules.minStepChange)
            if let next = candidates[(index + 1)...].firstIndex(where: { $0.area >= target }) {
                return next
            }
            return candidates.count - 1
        case .smaller:
            let target = area * (1 - rules.minStepChange)
            if let next = candidates[..<index].lastIndex(where: { $0.area <= target }) {
                return next
            }
            return 0
        }
    }

    /// The candidate that is "the same rectangle" as `rect`, if there is one.
    /// Used to keep the selection where it is when the pool is rebuilt.
    public func index(matching rect: CGRect, minIoU: CGFloat? = nil) -> Int? {
        let threshold = minIoU ?? rules.mergeIoU
        var best: (index: Int, overlap: CGFloat)?
        for (i, candidate) in candidates.enumerated() {
            let overlap = Self.iou(candidate.rect, rect)
            if overlap >= threshold, overlap > (best?.overlap ?? 0) {
                best = (i, overlap)
            }
        }
        return best?.index
    }

    /// Intersection over union: 1 for identical rectangles, 0 for disjoint ones.
    public static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let intersection = a.intersection(b)
        guard !intersection.isNull else { return 0 }
        let shared = intersection.width * intersection.height
        let total = a.width * a.height + b.width * b.height - shared
        return total > 0 ? shared / total : 0
    }

    private static func ascending(_ a: Candidate, _ b: Candidate) -> Bool {
        if a.area != b.area { return a.area < b.area }
        if a.rect.minY != b.rect.minY { return a.rect.minY < b.rect.minY }
        if a.rect.minX != b.rect.minX { return a.rect.minX < b.rect.minX }
        return a.sources.rawValue < b.sources.rawValue
    }

    /// Near-identical rectangles collapsed into one candidate. The rectangle
    /// kept is the one confirmed by more sources; ties go to the more precise
    /// source, and then to the larger rectangle, which is the one that
    /// includes the border or padding the smaller one leaves out.
    private struct Cluster {
        var candidate: Candidate
        var strength: (confirmations: Int, precision: Int)

        init(_ c: Candidate) {
            candidate = c
            strength = (c.sources.confirmationCount, c.sources.precision)
        }

        mutating func absorb(_ other: Candidate) {
            let otherStrength = (other.sources.confirmationCount, other.sources.precision)
            // Candidates arrive smallest first, so on a tie `other` is the larger.
            if otherStrength >= strength {
                candidate.rect = other.rect
                candidate.label = other.label ?? candidate.label
                strength = otherStrength
            } else if candidate.label == nil {
                candidate.label = other.label
            }
            candidate.sources.formUnion(other.sources)
        }
    }
}
