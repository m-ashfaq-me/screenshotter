import CoreGraphics
import ScreenshotterCore

/// Boxes found in the pixels of one display's frozen frame. Building it is the
/// expensive part and happens once per capture on a background queue; asking
/// it for candidates is cheap enough to do on every mouse move.
final class VisualSource: @unchecked Sendable {
    private let map: EdgeMap
    private let geometry: DisplayGeometry

    init?(frame: DisplayFrame) {
        // One map pixel per point on Retina; full resolution otherwise.
        let options = EdgeMap.Options(downscale: frame.geometry.scale >= 1.5 ? 2 : 1)
        guard let map = EdgeMap(cgImage: frame.image, options: options) else { return nil }
        self.map = map
        self.geometry = frame.geometry
    }

    /// Candidates enclosing a global point.
    func candidates(at point: CGPoint) -> [Candidate] {
        let pixel = Geometry.pixelPoint(fromGlobal: point, in: geometry)
        return OutwardWalk.boxes(in: map, x: pixel.x / map.downscale, y: pixel.y / map.downscale).map { box in
            Candidate(
                rect: Geometry.globalRect(fromPixels: box.scaled(by: map.downscale).rect, in: geometry),
                sources: .visual
            )
        }
    }
}
