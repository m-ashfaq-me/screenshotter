import CoreGraphics

/// Keyboard zoom into the selection: its first child, in reading order.
///
/// Scrolling smaller follows the pointer, which is where the user is looking.
/// From the keyboard the pointer is usually somewhere else, so `−` goes to
/// the first piece inside the box instead, the way Tab and VoiceOver start
/// at the top left. Like `NeighbourSearch` this works by looking: probe
/// points sweep the box in reading order, and the first one with a piece of
/// the box under it decides. Coordinates are global points, y growing
/// downward.
public enum ChildSearch {
    /// A child at least this wide and this tall a fraction of its parent is
    /// only a wrapper around the same content, and is passed through.
    public static let wrapperFraction: CGFloat = 0.95
    /// Children smaller than this on either side are specks: an icon, a
    /// divider, a bullet.
    public static let minimumSide: CGFloat = 8
    /// Children smaller than this fraction of the parent's area are too
    /// small to be the first real piece of it.
    public static let minimumAreaFraction: CGFloat = 0.004

    /// Points inside `parent` in reading order: rows from the top, each row
    /// left to right. The first row sits just inside the top edge, since a
    /// first child usually starts there.
    public static func probes(in parent: CGRect, columns: Int = 4, rows: Int = 6) -> [CGPoint] {
        guard parent.width > 2, parent.height > 2 else { return [] }
        let inset = CGSize(width: min(10, parent.width / 4), height: min(10, parent.height / 4))
        let inner = parent.insetBy(dx: inset.width, dy: inset.height)
        let columns = max(1, min(columns, Int(inner.width / 12) + 1))
        let rows = max(1, min(rows, Int(inner.height / 12) + 1))
        var points: [CGPoint] = []
        for row in 0..<rows {
            let y = rows == 1 ? inner.minY : inner.minY + inner.height * CGFloat(row) / CGFloat(rows - 1)
            for column in 0..<columns {
                let x = columns == 1 ? inner.minX : inner.minX + inner.width * CGFloat(column) / CGFloat(columns - 1)
                points.append(CGPoint(x: x, y: y))
            }
        }
        return points
    }

    /// The child of `parent` among the candidates at one probe point: the
    /// largest one inside it that is neither a wrapper of the same size nor
    /// a speck. The largest, because everything at the point inside the
    /// parent is a child or a grandchild, and the child is the one around
    /// the rest.
    public static func child(in pool: CandidatePool, of parent: CGRect) -> Candidate? {
        let area = parent.width * parent.height
        guard area > 0 else { return nil }
        let room = parent.insetBy(dx: -2, dy: -2)
        return pool.candidates
            .filter { candidate in
                let rect = candidate.rect
                guard candidate.sources.isDisjoint(with: [.window, .display]), room.contains(rect) else { return false }
                if rect.width >= parent.width * wrapperFraction && rect.height >= parent.height * wrapperFraction { return false }
                return min(rect.width, rect.height) >= minimumSide && rect.width * rect.height >= area * minimumAreaFraction
            }
            .max { $0.area < $1.area }
    }
}

/// Where keyboard zoom has been, so `=` then `−` comes back to the child it
/// left rather than the first one, and `−` then `=` to the parent it left.
/// It only holds while the box is the one the last zoom showed: any other
/// change (hover, scroll, arrows, a drag) makes `isValid(at:)` false and the
/// trail starts over.
public struct ZoomTrail: Sendable {
    /// Parents zoomed in from, nearest last.
    public private(set) var parents: [Candidate] = []
    /// Children zoomed out of, nearest last.
    public private(set) var children: [Candidate] = []
    /// The box the last zoom showed.
    public private(set) var at: CGRect?

    public init() {}

    public func isValid(at rect: CGRect) -> Bool {
        guard let at else { return false }
        return abs(at.minX - rect.minX) < 0.5 && abs(at.minY - rect.minY) < 0.5
            && abs(at.width - rect.width) < 0.5 && abs(at.height - rect.height) < 0.5
    }

    /// The child to go back to from `rect`, if `−` should retrace a step.
    public func childToRevisit(from rect: CGRect) -> Candidate? {
        guard isValid(at: rect), let last = children.last,
              rect.insetBy(dx: -2, dy: -2).contains(last.rect) else { return nil }
        return last
    }

    /// The parent to go back to from `rect`, if `=` should retrace a step.
    public func parentToRevisit(from rect: CGRect) -> Candidate? {
        guard isValid(at: rect), let last = parents.last,
              last.rect.insetBy(dx: -2, dy: -2).contains(rect) else { return nil }
        return last
    }

    /// Records a zoom in from `parent` to `child`.
    public mutating func zoomedIn(from parent: Candidate, to child: Candidate) {
        if !isValid(at: parent.rect) { self = ZoomTrail() }
        if let last = children.last, CandidatePool.iou(last.rect, child.rect) > 0.9 {
            children.removeLast()
        } else {
            children.removeAll()
        }
        parents.append(parent)
        at = child.rect
    }

    /// Records a zoom out from `child` to `parent`.
    public mutating func zoomedOut(from child: Candidate, to parent: Candidate) {
        if !isValid(at: child.rect) { self = ZoomTrail() }
        if let last = parents.last, CandidatePool.iou(last.rect, parent.rect) > 0.9 {
            parents.removeLast()
        } else {
            parents.removeAll()
        }
        children.append(child)
        at = parent.rect
    }
}
