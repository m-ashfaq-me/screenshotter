import CoreGraphics

/// One entry of the on-screen window list, front to back.
public struct WindowRecord: Equatable, Sendable {
    public var id: UInt32
    public var pid: Int32
    /// Window level. 0 is a normal app window; menus, the Dock and the menu bar
    /// are positive; the desktop is negative.
    public var layer: Int
    public var alpha: Double
    /// Global points.
    public var bounds: CGRect
    public var ownerName: String?
    public var title: String?

    public init(id: UInt32, pid: Int32, layer: Int, alpha: Double, bounds: CGRect, ownerName: String? = nil, title: String? = nil) {
        self.id = id
        self.pid = pid
        self.layer = layer
        self.alpha = alpha
        self.bounds = bounds
        self.ownerName = ownerName
        self.title = title
    }
}

extension WindowRecord: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, pid, layer, alpha, x, y, width, height, ownerName, title
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UInt32.self, forKey: .id)
        pid = try c.decode(Int32.self, forKey: .pid)
        layer = try c.decode(Int.self, forKey: .layer)
        alpha = try c.decode(Double.self, forKey: .alpha)
        bounds = CGRect(
            x: try c.decode(CGFloat.self, forKey: .x),
            y: try c.decode(CGFloat.self, forKey: .y),
            width: try c.decode(CGFloat.self, forKey: .width),
            height: try c.decode(CGFloat.self, forKey: .height)
        )
        ownerName = try c.decodeIfPresent(String.self, forKey: .ownerName)
        title = try c.decodeIfPresent(String.self, forKey: .title)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(pid, forKey: .pid)
        try c.encode(layer, forKey: .layer)
        try c.encode(alpha, forKey: .alpha)
        try c.encode(bounds.minX, forKey: .x)
        try c.encode(bounds.minY, forKey: .y)
        try c.encode(bounds.width, forKey: .width)
        try c.encode(bounds.height, forKey: .height)
        try c.encodeIfPresent(ownerName, forKey: .ownerName)
        try c.encodeIfPresent(title, forKey: .title)
    }
}

public enum WindowPicker {
    /// Layers at or above this are screen savers, cursors and other things that
    /// are never a screenshot target.
    static let maxLayer = 1000
    static let minSide: CGFloat = 12

    /// The frontmost real window under a point.
    ///
    /// - Parameters:
    ///   - records: front to back, as `CGWindowListCopyWindowInfo` returns them.
    ///   - displays: display frames in global points. Used to recognise
    ///     invisible full-screen helper windows.
    ///   - excludedPID: our own process, so the overlay and preview are ignored.
    public static func topmost(at point: CGPoint, in records: [WindowRecord], displays: [CGRect], excluding excludedPID: Int32? = nil) -> WindowRecord? {
        records.first { isSelectable($0, displays: displays, excluding: excludedPID) && $0.bounds.contains(point) }
    }

    public static func isSelectable(_ window: WindowRecord, displays: [CGRect], excluding excludedPID: Int32? = nil) -> Bool {
        if let excludedPID, window.pid == excludedPID { return false }
        guard window.alpha > 0.01 else { return false }
        guard window.bounds.width >= minSide, window.bounds.height >= minSide else { return false }
        guard window.layer >= 0, window.layer < maxLayer else { return false }
        if window.layer == 0 { return true }

        // Above the normal layer, a window the size of a whole display is a
        // transparent helper (the Dock's full-screen window, annotation tools,
        // notification overlays), not something the user can see.
        let area = window.bounds.width * window.bounds.height
        for display in displays {
            let overlap = window.bounds.intersection(display)
            guard !overlap.isNull else { continue }
            if overlap.width * overlap.height >= 0.95 * display.width * display.height, area >= 0.95 * display.width * display.height {
                return false
            }
        }
        return true
    }
}
