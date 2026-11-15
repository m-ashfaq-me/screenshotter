import Accelerate
import CoreGraphics
import Foundation

/// Two binary maps of one frozen frame: where horizontal edges are and where
/// vertical edges are. Built once per capture on a background thread; the
/// outward walk reads it on every mouse move.
///
/// Pipeline: grayscale (vImage) -> exact box downscale -> central-difference
/// gradient -> threshold (vDSP). Everything is vectorised, so the cost is a few
/// milliseconds for a Retina display.
public struct EdgeMap: Sendable {

    public struct Options: Equatable, Sendable {
        /// 2 halves the resolution (one map pixel per point on Retina), 1 keeps
        /// it. Use 1 for non-Retina displays.
        public var downscale: Int = 2
        /// Minimum brightness difference (0...255) across two map pixels for a
        /// pixel to count as an edge. Low on purpose: a white card on a
        /// light-gray page differs by about 10.
        public var threshold: Float = 6

        public init(downscale: Int = 2, threshold: Float = 6) {
            self.downscale = downscale
            self.threshold = threshold
        }
    }

    /// Byte order of one pixel in memory.
    public enum PixelFormat: Sendable {
        case bgra, rgba, argb, abgr

        /// Integer luma weights (sum 256) in memory byte order.
        var lumaMatrix: [Int16] {
            switch self {
            case .bgra: return [19, 183, 54, 0]
            case .rgba: return [54, 183, 19, 0]
            case .argb: return [0, 54, 183, 19]
            case .abgr: return [0, 19, 183, 54]
            }
        }
    }

    /// Size of the map in map pixels.
    public let width: Int
    public let height: Int
    /// Source pixels per map pixel.
    public let downscale: Int
    /// 1 where a horizontal edge passes (brightness changes going down).
    public let horizontal: [UInt8]
    /// 1 where a vertical edge passes (brightness changes going across).
    public let vertical: [UInt8]

    /// Builds the map from raw 32-bit pixels.
    public init?(pixels: UnsafeRawPointer, width srcWidth: Int, height srcHeight: Int, bytesPerRow: Int, format: PixelFormat, options: Options = Options()) {
        let factor = options.downscale == 1 ? 1 : 2
        let w = srcWidth / factor
        let h = srcHeight / factor
        guard w >= 3, h >= 3, bytesPerRow >= srcWidth * 4 else { return nil }

        // 1. Grayscale at full resolution.
        let grayBytes = UnsafeMutablePointer<UInt8>.allocate(capacity: srcWidth * srcHeight)
        defer { grayBytes.deallocate() }
        var source = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: pixels),
            height: vImagePixelCount(srcHeight), width: vImagePixelCount(srcWidth), rowBytes: bytesPerRow
        )
        var planar = vImage_Buffer(
            data: grayBytes,
            height: vImagePixelCount(srcHeight), width: vImagePixelCount(srcWidth), rowBytes: srcWidth
        )
        let matrix = format.lumaMatrix
        guard vImageMatrixMultiply_ARGB8888ToPlanar8(&source, &planar, matrix, 256, nil, 0, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
            return nil
        }

        // 2. Downscale into floats. A 2x2 box average keeps edges that sit on
        //    point boundaries perfectly sharp, which a resampling filter would
        //    smear across neighbouring rows.
        let count = w * h
        var gray = [Float](repeating: 0, count: count)
        gray.withUnsafeMutableBufferPointer { out in
            if factor == 1 {
                vDSP_vfltu8(grayBytes, 1, out.baseAddress!, 1, vDSP_Length(count))
            } else {
                let pairLength = w * 2
                var rowA = [Float](repeating: 0, count: pairLength)
                var rowB = [Float](repeating: 0, count: pairLength)
                let quarter: [Float] = [0.25, 0.25]
                for row in 0..<h {
                    vDSP_vfltu8(grayBytes + (2 * row) * srcWidth, 1, &rowA, 1, vDSP_Length(pairLength))
                    vDSP_vfltu8(grayBytes + (2 * row + 1) * srcWidth, 1, &rowB, 1, vDSP_Length(pairLength))
                    vDSP_vadd(rowA, 1, rowB, 1, &rowA, 1, vDSP_Length(pairLength))
                    vDSP_desamp(rowA, 2, quarter, out.baseAddress! + row * w, vDSP_Length(w), 2)
                }
            }
        }

        // 3. Gradients and threshold. `scratch[i]` holds |gray[i+k] - gray[i-k]|
        //    scaled so that 1.0 is exactly the threshold; clipping to 0...1 and
        //    truncating to a byte gives the binary map.
        var scratch = [Float](repeating: 0, count: count)
        var horizontalMap = [UInt8](repeating: 0, count: count)
        var verticalMap = [UInt8](repeating: 0, count: count)
        var scale = 1 / max(options.threshold, 0.001)
        var zero: Float = 0
        var one: Float = 1

        gray.withUnsafeBufferPointer { g in
            scratch.withUnsafeMutableBufferPointer { s in
                let grayBase = g.baseAddress!
                let scratchBase = s.baseAddress!

                // Difference between the row below and the row above.
                let verticalSpan = count - 2 * w
                vDSP_vsub(grayBase, 1, grayBase + 2 * w, 1, scratchBase + w, 1, vDSP_Length(verticalSpan))
                vDSP_vabs(scratchBase, 1, scratchBase, 1, vDSP_Length(count))
                vDSP_vsmul(scratchBase, 1, &scale, scratchBase, 1, vDSP_Length(count))
                vDSP_vclip(scratchBase, 1, &zero, &one, scratchBase, 1, vDSP_Length(count))
                horizontalMap.withUnsafeMutableBufferPointer { m in
                    vDSP_vfixu8(scratchBase, 1, m.baseAddress!, 1, vDSP_Length(count))
                }

                // Difference between the pixel to the right and to the left.
                vDSP_vclr(scratchBase, 1, vDSP_Length(count))
                vDSP_vsub(grayBase, 1, grayBase + 2, 1, scratchBase + 1, 1, vDSP_Length(count - 2))
                vDSP_vabs(scratchBase, 1, scratchBase, 1, vDSP_Length(count))
                vDSP_vsmul(scratchBase, 1, &scale, scratchBase, 1, vDSP_Length(count))
                vDSP_vclip(scratchBase, 1, &zero, &one, scratchBase, 1, vDSP_Length(count))
                verticalMap.withUnsafeMutableBufferPointer { m in
                    vDSP_vfixu8(scratchBase, 1, m.baseAddress!, 1, vDSP_Length(count))
                    // The flat subtraction wraps around row ends; the first and
                    // last column of every row are meaningless.
                    for row in 0..<h {
                        m[row * w] = 0
                        m[row * w + w - 1] = 0
                    }
                }
            }
        }

        self.width = w
        self.height = h
        self.downscale = factor
        self.horizontal = horizontalMap
        self.vertical = verticalMap
    }

    /// Builds the map from an image. Reads the image's own bytes when the
    /// layout is a plain 32-bit RGB one, otherwise redraws it once.
    public init?(cgImage: CGImage, options: Options = Options()) {
        if let format = Self.directFormat(of: cgImage),
           let data = cgImage.dataProvider?.data,
           let bytes = CFDataGetBytePtr(data),
           CFDataGetLength(data) >= cgImage.bytesPerRow * (cgImage.height - 1) + cgImage.width * 4 {
            self.init(pixels: bytes, width: cgImage.width, height: cgImage.height, bytesPerRow: cgImage.bytesPerRow, format: format, options: options)
            return
        }

        let width = cgImage.width
        let height = cgImage.height
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo
        ) else { return nil }
        context.interpolationQuality = .none
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        self.init(pixels: data, width: width, height: height, bytesPerRow: context.bytesPerRow, format: .bgra, options: options)
    }

    private static func directFormat(of image: CGImage) -> PixelFormat? {
        guard image.bitsPerPixel == 32, image.bitsPerComponent == 8,
              image.colorSpace?.model == .rgb
        else { return nil }
        let info = image.bitmapInfo
        guard !info.contains(.floatComponents) else { return nil }
        let order = info.intersection(.byteOrderMask)
        let little: Bool
        if order == .byteOrder32Little {
            little = true
        } else if order == .byteOrder32Big || order.isEmpty {
            little = false
        } else {
            return nil
        }
        switch image.alphaInfo {
        case .first, .premultipliedFirst, .noneSkipFirst:
            return little ? .bgra : .argb
        case .last, .premultipliedLast, .noneSkipLast:
            return little ? .abgr : .rgba
        default:
            return nil
        }
    }
}
