import AppKit
import ScreenCaptureKit
import ScreenshotterCore

/// One display's frozen frame at full resolution.
struct DisplayFrame: @unchecked Sendable {
    let displayID: CGDirectDisplayID
    let image: CGImage
    let geometry: DisplayGeometry
    let screen: NSScreen
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

/// Grabs one frame per display with ScreenCaptureKit.
///
/// Asking the system which displays exist is the slow part (tens of
/// milliseconds), so the answer is fetched ahead of time and reused; the
/// hotkey only pays for the frame itself.
@MainActor
final class ScreenGrabber {
    private var cached: SCShareableContent?
    private var prefetching = false

    /// Fetches the display list in the background. Does nothing without the
    /// Screen Recording grant, because asking would trigger the system prompt.
    func prefetch() {
        guard Permissions.hasScreenRecording, !prefetching else { return }
        prefetching = true
        Task { @MainActor in
            defer { self.prefetching = false }
            self.cached = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
    }

    /// Call when displays are added, removed or rearranged.
    func invalidate() {
        cached = nil
        prefetch()
    }

    /// `leavingOutOwnWindows` says one of our windows (the preview) was on
    /// screen a moment ago and may not be off it yet, so the frame must leave
    /// it out. That works by naming our app, which the cached list only does
    /// if we had a window up when it was fetched; at launch we did not, and
    /// the first capture over the preview would show it. Then the list is
    /// fetched again, while the preview is still in it.
    func grabAll(leavingOutOwnWindows: Bool = false) async throws -> [DisplayFrame] {
        if let cached, leavingOutOwnWindows, !cached.applications.contains(where: { $0.processID == getpid() }) {
            self.cached = nil
        }
        if let cached {
            do {
                return try await grab(using: cached)
            } catch {
                // The cached display list was stale. Ask again once.
                self.cached = nil
            }
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        cached = content
        return try await grab(using: content)
    }

    private func grab(using content: SCShareableContent) async throws -> [DisplayFrame] {
        let screens = NSScreen.screens
        // Leave our own windows (the preview thumbnail) out of the frame.
        let ownApps = content.applications.filter { $0.processID == getpid() }

        var jobs: [(SCContentFilter, SCStreamConfiguration, CGDirectDisplayID, NSScreen)] = []
        for display in content.displays {
            guard let screen = screens.first(where: { $0.displayID == display.displayID }) else { continue }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let scale = CGFloat(filter.pointPixelScale)
            let configuration = SCStreamConfiguration()
            configuration.width = Int((filter.contentRect.width * scale).rounded())
            configuration.height = Int((filter.contentRect.height * scale).rounded())
            configuration.showsCursor = false
            configuration.captureResolution = .best
            jobs.append((filter, configuration, display.displayID, screen))
        }
        guard !jobs.isEmpty else { throw GrabError.noDisplays }

        return try await withThrowingTaskGroup(of: DisplayFrame.self) { group in
            for (filter, configuration, displayID, screen) in jobs {
                group.addTask {
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                    let bounds = CGDisplayBounds(displayID)
                    let scale = bounds.width > 0 ? CGFloat(image.width) / bounds.width : 1
                    return DisplayFrame(
                        displayID: displayID, image: image,
                        geometry: DisplayGeometry(frame: bounds, scale: scale), screen: screen
                    )
                }
            }
            var frames: [DisplayFrame] = []
            for try await frame in group { frames.append(frame) }
            return frames
        }
    }

    enum GrabError: LocalizedError {
        case noDisplays
        var errorDescription: String? { "No displays available to capture." }
    }
}
