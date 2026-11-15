// Draws the app icon and writes Resources/AppIcon.icns.
//
//   swift scripts/make-icon.swift
//
// The picture is the idea of the app: one spot, and the nested rectangles you
// step through as you scroll outward from it.

import AppKit

func drawIcon(pixels: Int) -> Data {
    let representation = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    let graphics = NSGraphicsContext(bitmapImageRep: representation)!
    NSGraphicsContext.current = graphics
    let context = graphics.cgContext
    let size = CGFloat(pixels)

    // The standard macOS icon shape: a rounded square with a margin.
    let tile = CGRect(x: 0, y: 0, width: size, height: size).insetBy(dx: size * 0.098, dy: size * 0.098)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil)

    context.saveGState()
    context.addPath(tilePath)
    context.clip()
    let colors = [
        CGColor(red: 0.10, green: 0.13, blue: 0.30, alpha: 1),
        CGColor(red: 0.20, green: 0.33, blue: 0.82, alpha: 1),
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.minY), end: CGPoint(x: tile.maxX, y: tile.maxY), options: [])
    context.restoreGState()

    // Three nested selections, brighter toward the middle.
    let rings: [(inset: CGFloat, alpha: CGFloat)] = [(0.13, 0.28), (0.25, 0.55)]
    for ring in rings {
        let rect = tile.insetBy(dx: tile.width * ring.inset, dy: tile.width * ring.inset)
        context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: ring.alpha))
        context.setLineWidth(max(1, size * 0.028))
        context.addPath(CGPath(roundedRect: rect, cornerWidth: rect.width * 0.14, cornerHeight: rect.width * 0.14, transform: nil))
        context.strokePath()
    }
    let core = tile.insetBy(dx: tile.width * 0.37, dy: tile.width * 0.37)
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.addPath(CGPath(roundedRect: core, cornerWidth: core.width * 0.2, cornerHeight: core.width * 0.2, transform: nil))
    context.fillPath()

    graphics.flushGraphics()
    NSGraphicsContext.current = nil
    return representation.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let resources = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Screenshotter-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
_ = root

for points in [16, 32, 128, 256, 512] {
    try drawIcon(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try drawIcon(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}

let output = resources.appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.copyItem(at: iconset.appendingPathComponent("icon_256x256.png"), to: resources.appendingPathComponent("icon-preview.png"))
try? FileManager.default.removeItem(at: iconset)
guard iconutil.terminationStatus == 0 else {
    FileHandle.standardError.write(Data("iconutil failed\n".utf8))
    exit(1)
}
print("wrote \(output.path)")
