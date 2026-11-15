import AppKit
import CoreGraphics
import ScreenshotterCore

/// Reads the on-screen window list. Needs no permission: bounds, owner and
/// layer are always available (only window titles need Screen Recording).
enum WindowSource {
    /// Every on-screen window, front to back. Taken once per capture, at the
    /// moment the frame is frozen, so it matches what the overlay shows.
    static func snapshot() -> [WindowRecord] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary)
            else { return nil }
            return WindowRecord(
                id: id, pid: pid,
                layer: (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                alpha: (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1,
                bounds: bounds,
                ownerName: info[kCGWindowOwnerName as String] as? String,
                title: info[kCGWindowName as String] as? String
            )
        }
    }

    /// Displays in global points, with their backing scale.
    ///
    /// Read from `NSScreen` rather than `CGGetActiveDisplayList`, which has
    /// been seen to return an empty list to a process started from a terminal.
    static func displays() -> [DisplayGeometry] {
        let screens = NSScreen.screens
        // The primary screen is always first and defines both origins.
        let primaryHeight = screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        return screens.map { screen in
            var frame = Geometry.globalRect(fromAppKit: screen.frame, primaryHeight: primaryHeight)
            if let id = screen.displayID {
                let bounds = CGDisplayBounds(id)
                if bounds.width > 0, bounds.height > 0 { frame = bounds }
            }
            return DisplayGeometry(frame: frame, scale: screen.backingScaleFactor)
        }
    }

    /// Current pointer position in global points.
    static func mouseLocation() -> CGPoint {
        if let location = CGEvent(source: nil)?.location { return location }
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        return Geometry.globalPoint(fromAppKit: NSEvent.mouseLocation, primaryHeight: primaryHeight)
    }
}
