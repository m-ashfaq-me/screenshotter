import CoreGraphics

/// Several items of a list selected together: "these three emails".
///
/// It works like extending a selection in a list with Shift and the arrow
/// keys. The item the run started from is the anchor. Shift-down adds the row
/// below, unless the run already reaches above the anchor, in which case it
/// gives back its top row first; Shift-up mirrors that. A run grows along one
/// axis: rows with up and down, cards side by side with left and right.
/// Coordinates are global points, y growing downward.
public struct ItemRun: Equatable, Sendable {
    public let anchor: CGRect
    /// Items added before the anchor (above it, or to its left), nearest first.
    public private(set) var before: [CGRect] = []
    /// Items added after the anchor (below it, or to its right), nearest first.
    public private(set) var after: [CGRect] = []
    /// Set by the first item added.
    public private(set) var isVertical: Bool?

    public init(anchor: CGRect) {
        self.anchor = anchor
    }

    /// Every item, in order.
    public var items: [CGRect] { before.reversed() + [anchor] + after }

    /// The box around every item.
    public var bounds: CGRect { items.reduce(CGRect.null) { $0.union($1) } }

    public enum Change: Equatable, Sendable {
        /// Remove the item at the far end on the other side.
        case shrink
        /// Look for the next item beyond `edge`, in the direction pressed.
        case grow(from: CGRect)
        /// Across the run's axis: nothing to do.
        case none
    }

    /// What pressing Shift with `direction` does.
    public func change(for direction: MoveDirection) -> Change {
        let vertical = direction == .up || direction == .down
        if let isVertical, isVertical != vertical { return .none }
        let forward = direction == .down || direction == .right
        if forward {
            return before.isEmpty ? .grow(from: after.last ?? anchor) : .shrink
        }
        return after.isEmpty ? .grow(from: before.last ?? anchor) : .shrink
    }

    /// Applies `.shrink` for `direction`.
    public mutating func shrink(_ direction: MoveDirection) {
        let forward = direction == .down || direction == .right
        if forward, !before.isEmpty { before.removeLast() }
        if !forward, !after.isEmpty { after.removeLast() }
        if before.isEmpty, after.isEmpty { isVertical = nil }
    }

    /// Adds `item` at the end `direction` points to.
    public mutating func add(_ item: CGRect, _ direction: MoveDirection) {
        let forward = direction == .down || direction == .right
        if forward { after.append(item) } else { before.append(item) }
        isVertical = direction == .up || direction == .down
    }

    /// The next item beyond `edge` in `direction` among the candidates at
    /// one probe point: the same kind of box as `edge` (see
    /// `ListDetection.isSameKind`), on the far side of it, and not already
    /// in the run.
    public func next(in pool: CandidatePool, beyond edge: CGRect, _ direction: MoveDirection) -> CGRect? {
        let slack: CGFloat = 2
        let taken = items
        return pool.candidates.lazy.map(\.rect).first { rect in
            guard ListDetection.isSameKind(rect, as: edge) else { return false }
            let beyond: Bool
            switch direction {
            case .down: beyond = rect.minY >= edge.maxY - slack
            case .up: beyond = rect.maxY <= edge.minY + slack
            case .right: beyond = rect.minX >= edge.maxX - slack
            case .left: beyond = rect.maxX <= edge.minX + slack
            }
            return beyond && !taken.contains { CandidatePool.iou($0, rect) > 0.5 }
        }
    }
}
