import AppKit
import ApplicationServices
import ScreenshotterCore

/// Reads the element under a point, and its chain of parents, from another
/// app's accessibility tree.
///
/// Three things shape this file (plan, traps 1, 4 and 5):
///
/// - While the overlay is up, a system-wide "what is at this point" query
///   answers with our own overlay. So the caller finds the window under the
///   cursor from the window list and we ask that window's *application* instead.
/// - Chrome and Electron apps build their tree only when asked to. The first
///   query to such an app flips the switch; the tree is there for the next one.
/// - Apps can be slow or hung. Every message has a 100 ms timeout, queries run
///   on a background queue, only the newest request is kept, and the overlay
///   never waits.
final class AccessibilitySource {
    private let queue = DispatchQueue(label: "dev.screenshotter.accessibility", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: Request?
    private var running = false
    private var wokenApps = Set<pid_t>()

    /// Whether to switch on lazy accessibility trees in Chromium and Electron apps.
    var wakesLazyTrees = true

    private struct Request {
        let pid: pid_t
        let point: CGPoint
        let completion: ([Candidate]) -> Void
    }

    static let messagingTimeout: Float = 0.1
    static let chainDeadline: CFTimeInterval = 0.25
    static let maxDepth = 48

    init() {
        // Setting the timeout on the system-wide element applies it to every
        // accessibility message this process sends.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.messagingTimeout)
    }

    /// Asks for the element chain at `point` (global points) in the app `pid`.
    /// `completion` runs on the main queue. A request that is still waiting
    /// when a newer one arrives is dropped without a callback.
    func request(pid: pid_t, point: CGPoint, completion: @escaping ([Candidate]) -> Void) {
        lock.lock()
        pending = Request(pid: pid, point: point, completion: completion)
        let start = !running
        if start { running = true }
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let request = pending else {
                running = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()

            let result = chain(pid: request.pid, at: request.point)
            DispatchQueue.main.async { request.completion(result) }
        }
    }

    /// Synchronous query. Smallest element first, then each parent.
    func chain(pid: pid_t, at point: CGPoint) -> [Candidate] {
        let app = AXUIElementCreateApplication(pid)
        wake(app, pid: pid)

        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              var element = hit
        else { return [] }

        var result: [Candidate] = []
        let started = CFAbsoluteTimeGetCurrent()
        for _ in 0..<Self.maxDepth {
            let info = Self.describe(element)
            if info.role == (kAXApplicationRole as String) { break }
            if let frame = info.frame, frame.width > 0, frame.height > 0 {
                result.append(Candidate(rect: frame, sources: .accessibility, label: info.role))
            }
            guard let parent = info.parent else { break }
            element = parent
            if CFAbsoluteTimeGetCurrent() - started > Self.chainDeadline { break }
        }
        return result
    }

    /// Frame, role and parent in one round trip to the other app.
    private static func describe(_ element: AXUIElement) -> (frame: CGRect?, role: String?, parent: AXUIElement?) {
        let names = ["AXFrame", kAXRoleAttribute as String, kAXParentAttribute as String] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let list = values as? [AnyObject], list.count == 3
        else { return (nil, nil, nil) }

        var frame: CGRect?
        let frameValue = list[0]
        if CFGetTypeID(frameValue) == AXValueGetTypeID() {
            let value = frameValue as! AXValue
            var rect = CGRect.zero
            if AXValueGetType(value) == .cgRect, AXValueGetValue(value, .cgRect, &rect),
               rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite {
                frame = rect
            }
        }

        let role = list[1] as? String

        var parent: AXUIElement?
        let parentValue = list[2]
        if CFGetTypeID(parentValue) == AXUIElementGetTypeID() {
            parent = (parentValue as! AXUIElement)
        }
        return (frame, role, parent)
    }

    /// Chromium and Electron keep their accessibility tree switched off until
    /// an assistive app shows up. `AXManualAccessibility` is the switch Electron
    /// documents for exactly this; Chromium browsers answer to
    /// `AXEnhancedUserInterface`. Done once per app.
    private func wake(_ app: AXUIElement, pid: pid_t) {
        guard wakesLazyTrees else { return }
        lock.lock()
        let isNew = wokenApps.insert(pid).inserted
        lock.unlock()
        guard isNew else { return }

        if AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
            Log.info("accessibility: switched on the tree for pid \(pid) (AXManualAccessibility)")
            return
        }
        guard let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
              Self.chromiumPrefixes.contains(where: { bundleID.hasPrefix($0) })
        else { return }
        if AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) == .success {
            Log.info("accessibility: switched on the tree for \(bundleID) (AXEnhancedUserInterface)")
        }
    }

    private static let chromiumPrefixes = [
        "com.google.Chrome", "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac",
        "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]
}
