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
    /// Elements per chain checked for being an item of a list.
    static let maxListChecks = 8
    /// Siblings read on each side of an element to see whether it repeats.
    static let siblingReach = 2
    /// Parents with more children than this are only searched when the
    /// element knows its own index (table and outline rows do).
    static let maxChildrenScanned = 400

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

    /// Runs `work` on the queue that `request` uses, where `chain` may be
    /// called freely. For a batch of queries that must not race the hover.
    func perform(_ work: @escaping () -> Void) {
        queue.async(execute: work)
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
        var listChecks = 0
        for _ in 0..<Self.maxDepth {
            let info = Self.describe(element)
            if info.role == (kAXApplicationRole as String) { break }
            if let frame = info.frame, frame.width > 0, frame.height > 0 {
                var candidate = Candidate(rect: frame, sources: .accessibility, label: info.role, role: info.role)
                // Only the innermost few are looked at: list items sit near
                // the pointer, and each check costs a few round trips.
                if listChecks < Self.maxListChecks, let parent = info.parent,
                   !ListDetection.ignoredRoles.contains(info.role ?? ""),
                   CFAbsoluteTimeGetCurrent() - started < Self.chainDeadline / 2 {
                    listChecks += 1
                    candidate.isListItem = Self.isListItem(element, frame: frame, in: parent)
                }
                result.append(candidate)
            }
            guard let parent = info.parent else { break }
            element = parent
            if CFAbsoluteTimeGetCurrent() - started > Self.chainDeadline { break }
        }
        return result
    }

    /// Whether `element` is one item of a list: its nearest siblings are
    /// read one at a time, closest first, and reading stops as soon as the
    /// answer is known. Usually two round trips.
    private static func isListItem(_ element: AXUIElement, frame: CGRect, in parent: AXUIElement) -> Bool {
        guard let (siblings, position) = siblings(of: element, in: parent) else { return false }
        // Closest first: one before, one after, then two before, two after.
        let order = [position - 1, position + 1, position - 2, position + 2].filter { siblings.indices.contains($0) }
        var matches = 0, misses = 0
        for i in order {
            if let other = describe(siblings[i]).frame, ListDetection.isSameKind(other, as: frame) {
                matches += 1
                if matches >= ListDetection.minimumNeighbours { return true }
            } else {
                misses += 1
                // Neither neighbour is alike: not a list.
                if misses >= 2 { return false }
            }
        }
        return false
    }

    /// Up to `siblingReach` siblings on each side of `element`, read from
    /// its parent, and where `element` is among them. `nil` when it cannot
    /// be found among the parent's children cheaply.
    private static func siblings(of element: AXUIElement, in parent: AXUIElement) -> ([AXUIElement], Int)? {
        let children = kAXChildrenAttribute as CFString
        var count: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(parent, children, &count) == .success, count > 1 else { return nil }

        var index: Int?
        var indexValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXIndexAttribute as CFString, &indexValue) == .success,
           let number = indexValue as? Int, number >= 0, number < count {
            index = number
        }
        var window: [AXUIElement] = []
        var windowStart = 0
        var position = 0
        if let index {
            windowStart = max(0, index - siblingReach)
            position = index - windowStart
            let length = min(count, index + siblingReach + 1) - windowStart
            var values: CFArray?
            if AXUIElementCopyAttributeValues(parent, children, windowStart, length, &values) == .success {
                window = (values as? [AXUIElement]) ?? []
            }
            // An AXIndex is a row number, which is not always the position
            // among the parent's children (a table also has columns). Check.
            if !window.indices.contains(index - windowStart) || !CFEqual(window[index - windowStart], element) {
                window = []
            }
        }
        if window.isEmpty {
            guard count <= maxChildrenScanned else { return nil }
            var values: CFArray?
            guard AXUIElementCopyAttributeValues(parent, children, 0, count, &values) == .success,
                  let all = values as? [AXUIElement],
                  let found = all.firstIndex(where: { CFEqual($0, element) })
            else { return nil }
            windowStart = max(0, found - siblingReach)
            position = found - windowStart
            window = Array(all[windowStart..<min(all.count, found + siblingReach + 1)])
        }
        return (window, position)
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
