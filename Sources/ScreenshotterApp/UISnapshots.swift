import AppKit
import ScreenshotterCore
import SwiftUI

/// `Screenshotter --render-ui DIR`: draws the app's own interface into PNG
/// files without putting anything on screen and without any permission. A way
/// to review the UI remotely, and to see the selection pipeline run on a
/// saved image:
///
///     Screenshotter --render-ui out --frame screenshot.png --point 300,220
///
/// `--frame` is treated as the frozen frame of a 2x display and `--point` is
/// the cursor position on it, in points.
@MainActor
enum UISnapshots {
    static let usage = """
    usage: Screenshotter --render-ui DIR [--frame PNG] [--point X,Y] [--steps N]

      DIR          where to write onboarding.png, settings.png, preview.png, send-strip.png, overlay.png, overlay-text-open.png, overlay-text.png
      --frame PNG  image to use as the frozen screen (as captured from a 2x display)
      --point X,Y  cursor position on that image, in points (default: its centre)
      --steps N    scroll the selection N steps larger before drawing
    """

    static func run(arguments: [String]) -> Int32 {
        guard let directoryPath = arguments.first, !directoryPath.hasPrefix("--") else {
            FileHandle.standardError.write(Data((usage + "\n").utf8))
            return 64
        }
        var framePath: String?
        var point: CGPoint?
        var steps = 0
        var index = 1
        while index + 1 < arguments.count {
            let value = arguments[index + 1]
            switch arguments[index] {
            case "--frame": framePath = value
            case "--point":
                let parts = value.split(separator: ",").compactMap { Double($0) }
                if parts.count == 2 { point = CGPoint(x: parts[0], y: parts[1]) }
            case "--steps": steps = Int(value) ?? 0
            default: break
            }
            index += 2
        }

        let directory = URL(fileURLWithPath: directoryPath, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            _ = NSApplication.shared

            let onboarding = OnboardingWindowController()
            if let window = onboarding.windowForSnapshot() {
                try write(render(window: window), to: directory.appendingPathComponent("onboarding.png"))
            }

            let settingsWindow = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(settings: AppSettings(defaults: UserDefaults(suiteName: "dev.screenshotter.snapshot") ?? .standard))))
            settingsWindow.styleMask = [.titled, .closable]
            try write(render(window: settingsWindow), to: directory.appendingPathComponent("settings.png"))

            let frameImage = framePath.flatMap { loadImage($0) } ?? placeholderFrame()
            try renderOverlay(frameImage, point: point, steps: steps, to: directory)
        } catch {
            FileHandle.standardError.write(Data("render failed: \(error.localizedDescription)\n".utf8))
            return 70
        }
        print("wrote \(directory.path)")
        return 0
    }

    // MARK: Overlay and preview, driven by the real pipeline

    private static func renderOverlay(_ image: CGImage, point: CGPoint?, steps: Int, to directory: URL) throws {
        let scale: CGFloat = 2
        let geometry = DisplayGeometry(frame: CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale), scale: scale)
        guard let screen = NSScreen.screens.first else { return }
        let frame = DisplayFrame(displayID: 0, image: image, geometry: geometry, screen: screen)
        let cursor = point ?? CGPoint(x: geometry.frame.midX, y: geometry.frame.midY)

        var raw = [Candidate(rect: geometry.frame, sources: .display, label: "Display")]
        raw.append(contentsOf: VisualSource(frame: frame)?.candidates(at: cursor) ?? [])
        let pool = CandidatePool(raw, cursor: cursor, bounds: geometry.frame)
        var selected = pool.initialIndex
        for _ in 0..<max(0, steps) { selected = selected.map { pool.step(from: $0, .larger) } }

        for (name, debug) in [("overlay.png", false), ("overlay-debug.png", true)] {
            let view = OverlayView(frame: NSRect(origin: .zero, size: geometry.frame.size), image: image, scale: scale, displayID: 0)
            view.layoutSubtreeIfNeeded()
            if debug { view.setDebugCandidates(pool.candidates, displayOrigin: .zero) }
            view.showHint()
            if let selected {
                let rect = pool.candidates[selected].rect
                let label = debug ? "\(pool.candidates[selected].sources.names.joined(separator: "+"))  [\(selected + 1)/\(pool.candidates.count)]" : nil
                view.setSelection(rect, label: label)
                view.setChip(SelectionChip.State(canGrow: pool.step(from: selected, .larger) != selected))
            }
            guard let layer = view.layer else { continue }
            try write(render(layer: layer, size: geometry.frame.size, scale: scale), to: directory.appendingPathComponent(name))
        }

        // Text mode: the text lifted out of the dimming, with a selection
        // dragged from the cursor point down and to the right.
        let textView = OverlayView(frame: NSRect(origin: .zero, size: geometry.frame.size), image: image, scale: scale, displayID: 0)
        textView.layoutSubtreeIfNeeded()
        textView.setMode(.text, showingHint: false)
        // Only the text inside the focused box, as the controller does it.
        let box = selected.map { pool.candidates[$0].rect } ?? geometry.frame
        let all = TextRecognizer.lines(in: image, size: geometry.frame.size) ?? []
        textView.setSelection(box, label: nil)
        if let selected {
            textView.setChip(SelectionChip.State(canGrow: pool.step(from: selected, .larger) != selected))
        }
        textView.setTextLines(all.filter { box.insetBy(dx: -2, dy: -2).contains($0.rect) }, showingHint: false)
        textView.showHint()
        // As text mode opens: nothing selected, Copy All against the box.
        textView.showActionBar()
        if let layer = textView.layer {
            try write(render(layer: layer, size: geometry.frame.size, scale: scale), to: directory.appendingPathComponent("overlay-text-open.png"))
        }
        textView.selectText(from: cursor, to: CGPoint(x: cursor.x + 260, y: cursor.y + 70))
        textView.showActionBar()
        if let layer = textView.layer {
            try write(render(layer: layer, size: geometry.frame.size, scale: scale), to: directory.appendingPathComponent("overlay-text.png"))
        }

        // The preview thumbnail, for the region that would have been captured.
        if let selected,
           let cropped = image.cropping(to: Geometry.pixelRect(fromGlobal: pool.candidates[selected].rect, in: geometry)),
           let result = CaptureWriter.makeResult(from: CapturedRegion(image: cropped, scale: scale, screen: screen)) {
            let fit = min(PreviewController.maxSize.width / result.pointSize.width, PreviewController.maxSize.height / result.pointSize.height, 1)
            let size = CGSize(
                width: max(PreviewController.minSize.width, (result.pointSize.width * fit).rounded()),
                height: max(PreviewController.minSize.height, (result.pointSize.height * fit).rounded())
            )
            let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
            let view = PreviewView(frame: NSRect(origin: .zero, size: size), result: result)
            panel.contentView = view
            view.mouseEntered(with: NSEvent())   // show the hover buttons
            try write(render(window: panel), to: directory.appendingPathComponent("preview.png"))

            // The strip above a pile of three, with whichever apps are open.
            let urls = (1...3).map { URL(fileURLWithPath: "/tmp/capture-\($0).png") }
            for (name, copied) in [("send-strip.png", true), ("send-strip-not-copied.png", false)] {
                let bar = SendBar(destinations: SendDestination.current(), fileURLs: urls, allCopied: copied)
                let barSize = bar.fittingSize
                let backdrop = NSView(frame: NSRect(x: 0, y: 0, width: barSize.width + 40, height: barSize.height + 40))
                bar.frame = NSRect(x: 20, y: 20, width: barSize.width, height: barSize.height)
                backdrop.addSubview(bar)
                let barPanel = NSPanel(contentRect: backdrop.frame, styleMask: [.borderless], backing: .buffered, defer: true)
                barPanel.contentView = backdrop
                try write(render(window: barPanel), to: directory.appendingPathComponent(name))
            }
            try? FileManager.default.removeItem(at: result.fileURL)
        }
    }

    // MARK: Drawing

    private static func render(window: NSWindow) throws -> Data {
        guard let view = window.contentView else { throw CocoaError(.fileWriteUnknown) }
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        guard let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
        // Views draw only themselves; put the window's background behind them.
        if window.isOpaque, let graphics = NSGraphicsContext(bitmapImageRep: representation) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                NSRect(origin: .zero, size: view.bounds.size).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        view.cacheDisplay(in: view.bounds, to: representation)
        guard let data = representation.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    private static func render(layer: CALayer, size: CGSize, scale: CGFloat) throws -> Data {
        let width = Int(size.width * scale), height = Int(size.height * scale)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw CocoaError(.fileWriteUnknown) }
        context.scaleBy(x: scale, y: scale)
        layer.layoutIfNeeded()
        layer.render(in: context)
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    private static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    private static func loadImage(_ path: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// A plain mock window, used when no `--frame` is given.
    private static func placeholderFrame() -> CGImage {
        let width = 1600, height = 1000
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        func fill(_ rect: CGRect, _ gray: CGFloat) {
            context.setFillColor(gray: gray, alpha: 1)
            context.fill(rect)
        }
        fill(CGRect(x: 0, y: 0, width: width, height: height), 0.93)
        fill(CGRect(x: 0, y: 0, width: 400, height: height), 0.86)
        fill(CGRect(x: 500, y: 200, width: 900, height: 600), 1)
        fill(CGRect(x: 560, y: 560, width: 300, height: 160), 0.35)
        return context.makeImage()!
    }
}
