import CoreGraphics

public enum MoveDirection: Sendable {
    case left, right, up, down
}

/// Arrow-key navigation: the box next to the selection, at the same level.
///
/// The pool only knows what is under one point, and only the accessibility
/// source has a tree with siblings in it. So "the next one over" is found by
/// looking: probe points step away from the selection's edge, and at each one
/// the candidates there are compared with the selection's size. This works the
/// same for every source. Coordinates are global points, y growing downward.
public enum NeighbourSearch {
    /// A probe whose best candidate is this close in size ends the search.
    public static let goodMatch: CGFloat = 0.7
    /// Added to a candidate's size distance per probe it lies further out, so
    /// that of two imperfect matches the nearer one wins.
    public static let distancePenalty: CGFloat = 0.05

    /// Points to look at, nearest first, on the line through the middle of
    /// `rect`. The stride grows with distance but never beyond most of the
    /// selection's own extent, so a sibling of similar size cannot fall
    /// between two probes.
    public static func probes(from rect: CGRect, _ direction: MoveDirection, within bounds: CGRect, limit: Int = 24) -> [CGPoint] {
        let horizontal = direction == .left || direction == .right
        let maxStride = max((horizontal ? rect.width : rect.height) * 0.75, 12)
        var points: [CGPoint] = []
        var offset: CGFloat = 6
        var stride: CGFloat = 4
        while points.count < limit {
            let point: CGPoint
            switch direction {
            case .left: point = CGPoint(x: rect.minX - offset, y: rect.midY)
            case .right: point = CGPoint(x: rect.maxX + offset, y: rect.midY)
            case .up: point = CGPoint(x: rect.midX, y: rect.minY - offset)
            case .down: point = CGPoint(x: rect.midX, y: rect.maxY + offset)
            }
            guard bounds.contains(point) else { break }
            points.append(point)
            stride = min(stride * 1.6, maxStride)
            offset += stride
        }
        return points
    }

    /// The candidate at one probe point that best continues from `current`:
    /// the closest in size to `level` that is neither the selection again nor
    /// something around it. Windows and the display only count when the
    /// selection is itself a window, so stepping off the last button in a row
    /// does not select the window next door.
    public static func match(in pool: CandidatePool, from current: Candidate, level: CGSize) -> (candidate: Candidate, distance: CGFloat)? {
        let structural: CandidateSource = [.window, .display]
        let allowsStructural = !current.sources.isDisjoint(with: structural)
        var best: (candidate: Candidate, distance: CGFloat)?
        for candidate in pool.candidates {
            if candidate.sources.contains(.display) { continue }
            if !allowsStructural, !candidate.sources.isDisjoint(with: structural) { continue }
            if candidate.rect.insetBy(dx: -1, dy: -1).contains(current.rect) { continue }   // the same, or around it
            if CandidatePool.iou(candidate.rect, current.rect) > 0.5 { continue }
            let distance = CandidatePool.sizeDistance(candidate.rect.size, level)
            if distance < (best?.distance ?? .infinity) {
                best = (candidate, distance)
            }
        }
        return best
    }
}

/// Turns a trackpad pinch into discrete dial steps, like `ScrollStepper` does
/// for scrolling. Spreading the fingers grows the selection.
public struct PinchStepper: Equatable, Sendable {
    /// Magnification per step. A comfortable full pinch is about 0.6 to 1.
    public var threshold: CGFloat = 0.2

    private var accumulated: CGFloat = 0

    public init() {}

    /// - Parameter magnification: the event's change in scale; positive when
    ///   the fingers spread.
    /// - Returns: number of steps to take. Positive is larger, negative smaller.
    public mutating func feed(magnification: CGFloat, gestureBegan: Bool = false) -> Int {
        if gestureBegan { accumulated = 0 }
        guard magnification != 0, magnification.isFinite else { return 0 }
        if accumulated != 0, (accumulated > 0) != (magnification > 0) { accumulated = 0 }
        accumulated += magnification
        let steps = Int(accumulated / threshold)
        accumulated -= CGFloat(steps) * threshold
        return steps
    }
}
