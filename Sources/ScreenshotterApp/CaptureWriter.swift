import AppKit

/// A capture ready to hand to the rest of the system.
struct CaptureResult: @unchecked Sendable {
    let png: Data
    let tiff: Data?
    let image: NSImage
    /// Size in points, so it pastes at the size it had on screen.
    let pointSize: CGSize
    /// The PNG on disk, for dragging out and for opening in Preview.
    let fileURL: URL
    let screen: NSScreen?
}

/// Encoding, the clipboard, and files.
enum CaptureWriter {
    static var temporaryDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Screenshotter", isDirectory: true)
    }

    /// Encodes the region and writes it to a temporary PNG. Safe to call off
    /// the main thread; a full Retina screen takes a noticeable fraction of a
    /// second to compress.
    static func makeResult(from region: CapturedRegion) -> CaptureResult? {
        let representation = NSBitmapImageRep(cgImage: region.image)
        let pointSize = CGSize(
            width: CGFloat(region.image.width) / region.scale,
            height: CGFloat(region.image.height) / region.scale
        )
        // Recording the point size stores 144 dpi for Retina captures, which is
        // what makes them paste at the right size in other apps.
        representation.size = pointSize
        guard let png = representation.representation(using: .png, properties: [:]) else { return nil }
        let tiff = representation.representation(using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw])

        let image = NSImage(size: pointSize)
        image.addRepresentation(representation)

        let directory = temporaryDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = uniqueURL(in: directory, name: fileName(for: Date()))
        do {
            try png.write(to: url, options: .atomic)
        } catch {
            Log.info("could not write \(url.path): \(error.localizedDescription)")
            return nil
        }
        return CaptureResult(png: png, tiff: tiff, image: image, pointSize: pointSize, fileURL: url, screen: region.screen)
    }

    static func copyToClipboard(_ result: CaptureResult) {
        let item = NSPasteboardItem()
        item.setData(result.png, forType: .png)
        if let tiff = result.tiff { item.setData(tiff, forType: .tiff) }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    /// Several captures as one clipboard entry, oldest first, so a single
    /// paste gives all of them. Each carries its file as well as its picture:
    /// apps that take only one picture from the clipboard do take every file.
    static func copyToClipboard(_ results: [CaptureResult]) {
        guard results.count > 1 else {
            if let only = results.first { copyToClipboard(only) }
            return
        }
        let items = results.map { result -> NSPasteboardItem in
            let item = NSPasteboardItem()
            item.setString(result.fileURL.absoluteString, forType: .fileURL)
            item.setData(result.png, forType: .png)
            if let tiff = result.tiff { item.setData(tiff, forType: .tiff) }
            return item
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
    }

    static func copyTextToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Copies the capture into `folder` and returns where it went.
    @discardableResult
    static func save(_ result: CaptureResult, to folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = uniqueURL(in: folder, name: result.fileURL.lastPathComponent)
        try result.png.write(to: destination, options: .atomic)
        return destination
    }

    /// "Screenshot 2026-11-14 at 20.31.05.png", like the system's own.
    static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(formatter.string(from: date)).png"
    }

    private static func uniqueURL(in directory: URL, name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var url = directory.appendingPathComponent(name)
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(base) \(counter).\(ext)")
            counter += 1
        }
        return url
    }

    /// Temporary PNGs are kept for a day so a drag that is still being
    /// processed by another app never loses its file.
    static func removeOldTemporaryFiles() {
        let directory = temporaryDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < cutoff { try? FileManager.default.removeItem(at: file) }
        }
    }
}
