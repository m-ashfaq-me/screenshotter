import CoreGraphics

/// One display, described in the coordinate space every other module uses.
///
/// There are three coordinate systems in play (plan, trap 2):
///
/// 1. **Global** – points, origin at the top-left of the primary display, y grows
///    downward. This is what the Accessibility API, `CGWindowList` and
///    `CGDisplayBounds` speak. Everything in ScreenshotterCore is in this space
///    unless a name says otherwise.
/// 2. **AppKit** – points, origin at the bottom-left of the primary display, y
///    grows upward. `NSScreen.frame`, `NSWindow.frame`, `NSEvent.mouseLocation`.
/// 3. **Pixels** – the captured frame of one display. Origin at the top-left of
///    that display's image, `scale` pixels per point (2 on Retina).
public struct DisplayGeometry: Equatable, Sendable {
    /// Display bounds in global points.
    public var frame: CGRect
    /// Pixels per point.
    public var scale: CGFloat

    public init(frame: CGRect, scale: CGFloat) {
        self.frame = frame
        self.scale = scale
    }

    public var pixelWidth: Int { Int((frame.width * scale).rounded()) }
    public var pixelHeight: Int { Int((frame.height * scale).rounded()) }
}

public enum Geometry {

    // MARK: AppKit <-> global

    /// `primaryHeight` is the height in points of the primary display (the one
    /// whose global origin is 0,0).
    public static func globalPoint(fromAppKit p: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    public static func appKitPoint(fromGlobal p: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    public static func globalRect(fromAppKit r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    public static func appKitRect(fromGlobal r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    // MARK: global <-> display-local points (top-left origin)

    public static func localPoint(fromGlobal p: CGPoint, in display: DisplayGeometry) -> CGPoint {
        CGPoint(x: p.x - display.frame.minX, y: p.y - display.frame.minY)
    }

    public static func globalPoint(fromLocal p: CGPoint, in display: DisplayGeometry) -> CGPoint {
        CGPoint(x: p.x + display.frame.minX, y: p.y + display.frame.minY)
    }

    public static func localRect(fromGlobal r: CGRect, in display: DisplayGeometry) -> CGRect {
        r.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
    }

    public static func globalRect(fromLocal r: CGRect, in display: DisplayGeometry) -> CGRect {
        r.offsetBy(dx: display.frame.minX, dy: display.frame.minY)
    }

    // MARK: global <-> pixels of one display's captured frame

    /// Integral pixel rectangle, clamped to the display's frame. Each edge is
    /// rounded to the nearest pixel so a rectangle and its neighbour never
    /// overlap or leave a gap.
    public static func pixelRect(fromGlobal r: CGRect, in display: DisplayGeometry) -> CGRect {
        let local = localRect(fromGlobal: r.standardized, in: display)
        let maxX = CGFloat(display.pixelWidth)
        let maxY = CGFloat(display.pixelHeight)
        let x0 = min(max((local.minX * display.scale).rounded(), 0), maxX)
        let y0 = min(max((local.minY * display.scale).rounded(), 0), maxY)
        let x1 = min(max((local.maxX * display.scale).rounded(), 0), maxX)
        let y1 = min(max((local.maxY * display.scale).rounded(), 0), maxY)
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    public static func globalRect(fromPixels r: CGRect, in display: DisplayGeometry) -> CGRect {
        CGRect(
            x: r.minX / display.scale + display.frame.minX,
            y: r.minY / display.scale + display.frame.minY,
            width: r.width / display.scale,
            height: r.height / display.scale
        )
    }

    /// The pixel under a global point, clamped so it is always a valid index.
    public static func pixelPoint(fromGlobal p: CGPoint, in display: DisplayGeometry) -> (x: Int, y: Int) {
        let local = localPoint(fromGlobal: p, in: display)
        let x = Int((local.x * display.scale).rounded(.down))
        let y = Int((local.y * display.scale).rounded(.down))
        return (
            min(max(x, 0), max(display.pixelWidth - 1, 0)),
            min(max(y, 0), max(display.pixelHeight - 1, 0))
        )
    }

    // MARK: display-local points <-> an unflipped view covering that display

    /// A view that fills a display has a bottom-left origin; local points have a
    /// top-left origin.
    public static func viewRect(fromLocal r: CGRect, viewHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: viewHeight - r.maxY, width: r.width, height: r.height)
    }

    public static func localPoint(fromView p: CGPoint, viewHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: viewHeight - p.y)
    }

    // MARK: lookup

    /// Index of the display containing a global point, or the nearest one when
    /// the point sits exactly on an outer edge.
    public static func displayIndex(containing p: CGPoint, in displays: [DisplayGeometry]) -> Int? {
        if let i = displays.firstIndex(where: { $0.frame.contains(p) }) { return i }
        var best: (index: Int, distance: CGFloat)?
        for (i, d) in displays.enumerated() {
            let dx = max(d.frame.minX - p.x, 0, p.x - d.frame.maxX)
            let dy = max(d.frame.minY - p.y, 0, p.y - d.frame.maxY)
            let dist = dx * dx + dy * dy
            if best == nil || dist < best!.distance { best = (i, dist) }
        }
        return best?.index
    }
}
