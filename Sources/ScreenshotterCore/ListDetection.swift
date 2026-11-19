import CoreGraphics

/// Recognises an item in a list or grid: a rectangle with neighbours of the
/// same size lined up beside it, like the rows of an inbox, the files in a
/// Finder list or the cards on a web page.
///
/// In a list the item is the unit people capture, and its parent is the
/// list. Without this an inbox row, a thin strip, scores below both the
/// noise inside it and the whole list around it.
public enum ListDetection {
    /// Neighbours of the same kind needed, besides the item itself. Two, so
    /// a pair of buttons (OK and Cancel) is not a list.
    public static let minimumNeighbours = 2

    /// Roles that are never treated as list items: controls repeat in rows
    /// (toolbars, segmented controls, radio groups) without being content.
    public static let ignoredRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXMenuItem", "AXMenuBarItem", "AXStaticText", "AXTextField", "AXLink",
        "AXDisclosureTriangle", "AXIncrementor", "AXSlider", "AXScrollBar", "AXSplitter",
    ]

    /// True when at least `minimumNeighbours` of `siblings` are the same
    /// size as `rect` and stacked against it, in a column or a row.
    public static func isListItem(_ rect: CGRect, siblings: [CGRect]) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        return siblings.filter { isSameKind($0, as: rect) }.count >= minimumNeighbours
    }

    /// Same size, lined up on one edge, and close: the next row of a
    /// column or the next card of a row.
    public static func isSameKind(_ other: CGRect, as rect: CGRect) -> Bool {
        guard other.width > 0, other.height > 0, !other.equalTo(rect) else { return false }
        let widthRatio = other.width / rect.width, heightRatio = other.height / rect.height
        guard (0.9...1.1).contains(widthRatio), (0.75...1.33).contains(heightRatio) else { return false }
        let alignment: CGFloat = 4
        // A column: same left edge, one above the other with little gap.
        if abs(other.minX - rect.minX) <= alignment {
            let gap = max(other.minY - rect.maxY, rect.minY - other.maxY)
            // Rows further away still count while they keep the pitch, so a
            // neighbour two rows down is as good as the next one.
            return gap >= -1 && gap <= max(8, rect.height * 0.5) + rect.height * 1.5
        }
        // A row of cards: same top edge, side by side.
        if abs(other.minY - rect.minY) <= alignment {
            let gap = max(other.minX - rect.maxX, rect.minX - other.maxX)
            return gap >= -1 && gap <= max(8, rect.width * 0.5) + rect.width * 1.5
        }
        return false
    }
}
