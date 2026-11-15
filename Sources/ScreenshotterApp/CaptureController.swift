import AppKit
import ScreenshotterCore

/// A finished selection, cropped from the frozen frame at full resolution.
struct CapturedRegion: @unchecked Sendable {
    let image: CGImage
    /// Pixels per point of the display it came from.
    let scale: CGFloat
    let screen: NSScreen
}

/// Runs one capture from hotkey to click:
///
/// 1. freeze every display, 2. show the overlays, 3. keep a pool of candidate
/// rectangles for wherever the cursor is, 4. let scroll walk the pool,
/// 5. crop on click.
@MainActor
final class CaptureController: OverlayDelegate {
    enum State { case idle, grabbing, selecting }
    private(set) var state: State = .idle

    var onCapture: ((CapturedRegion) -> Void)?
    /// Text mode: the user selected text on the frozen screen.
    var onTextCopied: ((String, NSScreen?) -> Void)?
    var onNeedsPermissions: (() -> Void)?
    /// Called before the screen is frozen, to get our own windows out of the way.
    var willBegin: (() -> Void)?

    private let grabber: ScreenGrabber
    private let settings: AppSettings
    private let accessibility = AccessibilitySource()

    // One capture's worth of state.
    private var session = 0
    private var frames: [CGDirectDisplayID: DisplayFrame] = [:]
    private var overlays: [CGDirectDisplayID: OverlayWindow] = [:]
    private var visualSources: [CGDirectDisplayID: VisualSource] = [:]
    private var windows: [WindowRecord] = []
    private var displayBounds: [CGRect] = []
    private var accessibilityAllowed = false

    // What is under the cursor right now.
    private var cursor: CGPoint = .zero
    private var currentDisplay: CGDirectDisplayID?
    private var currentWindow: WindowRecord?
    private var accessibilityCandidates: [Candidate] = []
    private var visualCandidates: [Candidate] = []
    private var accessibilityRequested = 0
    private var accessibilityApplied = 0
    private var pool = CandidatePool([], cursor: .zero)
    private var selectedIndex: Int?
    /// The size of selection the user is working at. Hovering picks, at each
    /// new place, the candidate closest to this size, so the box moves between
    /// siblings and only scrolling changes how deep it goes. Nil until an
    /// element has been shown; the pool's own starting rule applies until then.
    private var level: CGSize?
    private var stepper = ScrollStepper()

    // Keeping the hover calm. Without these the box moves on every element
    // boundary the cursor crosses, and often twice per move.
    /// How long the pool waits for the accessibility answer to a move before
    /// it is rebuilt with what is already known.
    private static let accessibilityWait: TimeInterval = 0.05
    /// How long the cursor must stay on a new target before the box moves.
    private static let hoverDwell: TimeInterval = 0.07
    /// Pending while a move waits for its accessibility answer.
    private var accessibilityDeadline: DispatchWorkItem?
    /// Pending while a new hover target waits out the dwell.
    private var dwell: DispatchWorkItem?
    private var dwellRect: CGRect?
    /// The rectangle the overlay is showing, which can trail the pool.
    private var shownRect: CGRect?

    // Text mode (T): select text on the frozen screen instead of an element.
    private var textMode = false
    private var textLines: [CGDirectDisplayID: [TextLine]] = [:]
    private var textRequested: Set<CGDirectDisplayID> = []

    init(grabber: ScreenGrabber, settings: AppSettings) {
        self.grabber = grabber
        self.settings = settings
    }

    /// The hotkey: starts a capture, or cancels the one in progress.
    func toggle() {
        if state == .idle { begin() } else { cancel() }
    }

    // MARK: Starting

    private func begin() {
        let started = CFAbsoluteTimeGetCurrent()
        guard Permissions.hasScreenRecording else {
            Log.info("screen recording permission missing")
            onNeedsPermissions?()
            return
        }
        state = .grabbing
        session += 1
        let session = session
        willBegin?()

        accessibility.wakesLazyTrees = settings.wakeLazyAccessibility
        accessibilityAllowed = Permissions.hasAccessibility
        windows = WindowSource.snapshot()
        displayBounds = WindowSource.displays().map(\.frame)

        Task { @MainActor in
            do {
                let grabbed = try await self.grabber.grabAll()
                guard self.state == .grabbing, self.session == session else { return }
                self.present(grabbed, started: started)
            } catch {
                guard self.session == session else { return }
                self.state = .idle
                Log.info("capture failed: \(error.localizedDescription)")
                if Permissions.hasScreenRecording { NSSound.beep() } else { self.onNeedsPermissions?() }
            }
        }
    }

    private func present(_ grabbed: [DisplayFrame], started: CFAbsoluteTime) {
        guard !grabbed.isEmpty else {
            state = .idle
            return
        }
        state = .selecting
        stepper = ScrollStepper()
        level = nil
        textMode = false
        selectedIndex = nil
        currentWindow = nil
        accessibilityCandidates = []
        visualCandidates = []
        cancelPendingUpdates()
        shownRect = nil

        for frame in grabbed {
            frames[frame.displayID] = frame
            let overlay = OverlayWindow(frame: frame, delegate: self)
            overlays[frame.displayID] = overlay
            overlay.orderFrontRegardless()
        }

        let mouse = WindowSource.mouseLocation()
        let underCursor = displayID(containing: mouse) ?? grabbed[0].displayID
        if let overlay = overlays[underCursor] {
            overlay.makeKey()
            overlay.makeFirstResponder(overlay.overlayView)
            overlay.overlayView.showHint()
        }
        Log.info("hotkey-to-overlay: \(Log.milliseconds(since: started)) (\(grabbed.count) display\(grabbed.count == 1 ? "" : "s"))")

        buildVisualSources(first: underCursor)
        pointerMoved(to: mouse)
    }

    /// Edge maps are built off the main thread, the display under the cursor
    /// first. Until one is ready that display simply has no visual candidates.
    private func buildVisualSources(first: CGDirectDisplayID) {
        let session = session
        let ordered = frames.values.sorted { a, _ in a.displayID == first }
        for frame in ordered {
            DispatchQueue.global(qos: .userInitiated).async {
                let started = CFAbsoluteTimeGetCurrent()
                let source = VisualSource(frame: frame)
                let elapsed = Log.milliseconds(since: started)
                DispatchQueue.main.async {
                    guard self.session == session, self.state == .selecting else { return }
                    Log.info("edge map for display \(frame.displayID): \(elapsed)")
                    self.visualSources[frame.displayID] = source
                    if self.currentDisplay == frame.displayID {
                        self.visualCandidates = source?.candidates(at: self.cursor) ?? []
                        // A move still waiting for accessibility rebuilds anyway.
                        if self.accessibilityDeadline == nil { self.rebuildPool() }
                    }
                }
            }
        }
    }

    // MARK: Following the cursor

    private func displayID(containing point: CGPoint) -> CGDirectDisplayID? {
        let list = Array(frames.values)
        guard let index = Geometry.displayIndex(containing: point, in: list.map(\.geometry)) else { return nil }
        return list[index].displayID
    }

    private func pointerMoved(to point: CGPoint) {
        guard state == .selecting, !textMode, let display = displayID(containing: point) else { return }
        cursor = point
        currentDisplay = display

        let window = WindowPicker.topmost(at: point, in: windows, displays: displayBounds, excluding: getpid())
        if window?.id != currentWindow?.id {
            // Elements of the previous window mean nothing here. Within one
            // window the previous chain is kept until the new one arrives:
            // whatever still contains the cursor is still right.
            accessibilityCandidates = []
        }
        currentWindow = window
        visualCandidates = visualSources[display]?.candidates(at: point) ?? []
        if requestAccessibility() {
            // One update per move: wait for the answer rather than showing a
            // guess now and correcting it a moment later.
            awaitAccessibility()
        } else {
            rebuildPool()
        }
    }

    /// Rebuilds the pool if the accessibility answer is late or never comes
    /// (a request overtaken by a newer one gets no callback). A deadline
    /// already running is left alone, so a moving cursor cannot postpone it.
    private func awaitAccessibility() {
        guard accessibilityDeadline == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.state == .selecting else { return }
                self.accessibilityDeadline = nil
                self.rebuildPool()
            }
        }
        accessibilityDeadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.accessibilityWait, execute: item)
    }

    private func cancelPendingUpdates() {
        accessibilityDeadline?.cancel()
        accessibilityDeadline = nil
        dwell?.cancel()
        dwell = nil
        dwellRect = nil
    }

    /// False when there is nothing to ask, so nothing to wait for.
    @discardableResult
    private func requestAccessibility() -> Bool {
        guard accessibilityAllowed, let window = currentWindow else { return false }
        accessibilityRequested += 1
        let request = accessibilityRequested
        let session = session
        let windowID = window.id
        accessibility.request(pid: window.pid, point: cursor) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, self.session == session, self.state == .selecting,
                      request > self.accessibilityApplied, self.currentWindow?.id == windowID
                else { return }   // late or out of order: drop it
                self.accessibilityApplied = request
                self.accessibilityCandidates = result
                // An answer to an older move is kept, but the pool waits for
                // the latest one (or the deadline).
                if request == self.accessibilityRequested {
                    self.accessibilityDeadline?.cancel()
                    self.accessibilityDeadline = nil
                }
                if self.accessibilityDeadline == nil { self.rebuildPool() }
            }
        }
        return true
    }

    private func rebuildPool() {
        guard let display = currentDisplay, let frame = frames[display] else { return }
        let displayRect = frame.geometry.frame

        var raw: [Candidate] = [Candidate(rect: displayRect, sources: .display, label: "Display")]
        if let window = currentWindow {
            raw.append(Candidate(rect: window.bounds, sources: .window, label: window.ownerName))
            // A scroll view's content can be far larger than its window.
            for candidate in accessibilityCandidates {
                let visible = candidate.rect.intersection(window.bounds)
                if !visible.isNull {
                    raw.append(Candidate(rect: visible, sources: candidate.sources, label: candidate.label))
                }
            }
        }
        raw.append(contentsOf: visualCandidates)

        let previous = selectedIndex.flatMap { pool.candidates.indices.contains($0) ? pool.candidates[$0] : nil }
        pool = CandidatePool(raw, cursor: cursor, bounds: displayRect)
        guard let level else {
            selectedIndex = pool.initialIndex
            renderWhenSettled()
            return
        }
        selectedIndex = pool.index(nearestInSize: level, preferring: previous?.rect)

        // Hovering never zooms out. In the gap between two siblings, or on
        // empty space beside them, the only things under the cursor are their
        // containers. The selection then stays where it was, cursor outside it
        // or not, until the cursor reaches something else at this level.
        // Scrolling is the way to a container.
        if let previous, let index = selectedIndex, Self.encloses(pool.candidates[index].rect, previous.rect) {
            pool = CandidatePool(raw, cursor: cursor, bounds: displayRect, keeping: previous)
            selectedIndex = pool.index(matching: previous.rect) ?? selectedIndex
        }
        renderWhenSettled()
    }

    /// True when `outer` is a larger rectangle around `inner`.
    private static func encloses(_ outer: CGRect, _ inner: CGRect) -> Bool {
        outer.insetBy(dx: -1, dy: -1).contains(inner) && !isSame(outer, inner)
    }

    /// Moves the box to the pool's selection once the cursor has stayed on it
    /// for `hoverDwell`, so sweeping across a toolbar does not drag the box
    /// through every button on the way. The first box and an unchanged box are
    /// shown at once, and so is a scroll step, which does not come through here.
    private func renderWhenSettled() {
        let target = selectedIndex.flatMap { pool.candidates.indices.contains($0) ? pool.candidates[$0].rect : nil }
        guard let target, let shown = shownRect, !Self.isSame(target, shown) else {
            render()
            return
        }
        if dwell != nil, let dwellRect, Self.isSame(dwellRect, target) { return }   // already counting
        dwell?.cancel()
        dwellRect = target
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.state == .selecting else { return }
                self.render()
            }
        }
        dwell = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDwell, execute: item)
    }

    private static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.25 && abs(a.minY - b.minY) < 0.25
            && abs(a.width - b.width) < 0.25 && abs(a.height - b.height) < 0.25
    }

    /// Shows the pool's selection now, ending any dwell.
    private func render() {
        guard !textMode else { return }
        dwell?.cancel()
        dwell = nil
        dwellRect = nil
        let shown = selectedIndex.flatMap { pool.candidates.indices.contains($0) ? pool.candidates[$0] : nil }
        shownRect = shown?.rect
        // The first element shown sets the level for the rest of the capture,
        // until the user scrolls. Data that arrives later for the same spot
        // (the edge map, a slow accessibility answer) then cannot swap the box
        // for the element's parent. A window or display shown only because
        // nothing smaller was known yet does not count.
        if level == nil, let shown, shown.sources.isDisjoint(with: [.window, .display]) {
            level = shown.rect.size
        }
        for (id, overlay) in overlays {
            guard id == currentDisplay, let frame = frames[id], let index = selectedIndex, pool.candidates.indices.contains(index) else {
                overlay.overlayView.setSelection(nil, label: nil)
                overlay.overlayView.setDebugCandidates([], displayOrigin: .zero)
                continue
            }
            let candidate = pool.candidates[index]
            // No label in normal use. The debug view names the sources.
            var label: String?
            if settings.showDebugCandidates {
                var text = candidate.sources.names.joined(separator: "+")
                if let name = candidate.label { text += "  \(name)" }
                label = text + "  [\(index + 1)/\(pool.candidates.count)]"
            }
            overlay.overlayView.setDebugCandidates(
                settings.showDebugCandidates ? pool.candidates : [],
                displayOrigin: frame.geometry.frame.origin
            )
            overlay.overlayView.setSelection(Geometry.localRect(fromGlobal: candidate.rect, in: frame.geometry), label: label)
        }
    }

    private func step(_ direction: StepDirection, count: Int = 1) {
        guard state == .selecting, var index = selectedIndex else { return }
        for _ in 0..<count { index = pool.step(from: index, direction) }
        guard index != selectedIndex else { return }
        selectedIndex = index
        level = pool.candidates[index].rect.size
        // A light trackpad tick per step, like a detent on a dial. Does
        // nothing on hardware without haptics.
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        render()
    }

    // MARK: Finishing

    private func confirm() {
        guard state == .selecting,
              let display = currentDisplay, let frame = frames[display],
              let index = selectedIndex, pool.candidates.indices.contains(index)
        else {
            cancel()
            return
        }
        let rect = pool.candidates[index].rect
        let pixels = Geometry.pixelRect(fromGlobal: rect, in: frame.geometry)
        guard pixels.width >= 1, pixels.height >= 1, let cropped = frame.image.cropping(to: pixels) else {
            cancel()
            return
        }
        Log.info("captured \(Int(pixels.width))x\(Int(pixels.height)) px from \(pool.candidates[index].sources.names.joined(separator: "+"))")
        let region = CapturedRegion(image: cropped, scale: frame.geometry.scale, screen: frame.screen)
        end()
        onCapture?(region)
    }

    func cancel() {
        guard state != .idle else { return }
        end()
    }

    private func end() {
        session += 1
        state = .idle
        for overlay in overlays.values { overlay.orderOut(nil) }
        overlays.removeAll()
        cancelPendingUpdates()
        shownRect = nil
        frames.removeAll()
        visualSources.removeAll()
        textMode = false
        textLines.removeAll()
        textRequested.removeAll()
        windows.removeAll()
        accessibilityCandidates.removeAll()
        visualCandidates.removeAll()
        pool = CandidatePool([], cursor: .zero)
        selectedIndex = nil
        currentDisplay = nil
        currentWindow = nil
        // Windows and displays may have changed while we were busy.
        grabber.prefetch()
    }

    // MARK: OverlayDelegate

    func overlay(_ displayID: CGDirectDisplayID, pointerMovedTo local: CGPoint) {
        guard let frame = frames[displayID] else { return }
        pointerMoved(to: Geometry.globalPoint(fromLocal: local, in: frame.geometry))
    }

    func overlayScrolled(_ event: NSEvent) {
        // "Grow" should be the same physical gesture whether or not natural
        // scrolling is on: wheel away from you, or two fingers up.
        var delta = event.scrollingDeltaY
        if event.isDirectionInvertedFromDevice { delta = -delta }
        if settings.invertScroll { delta = -delta }
        let steps = stepper.feed(
            delta: delta,
            isPrecise: event.hasPreciseScrollingDeltas,
            gestureBegan: event.phase.contains(.began),
            isMomentum: !event.momentumPhase.isEmpty
        )
        if steps != 0 { step(steps > 0 ? .larger : .smaller, count: abs(steps)) }
    }

    func overlayConfirmed() { confirm() }
    func overlayCancelled() { cancel() }
    func overlayStepped(_ direction: StepDirection) { step(direction) }

    func overlayToggledDebug() {
        settings.showDebugCandidates.toggle()
        render()
    }

    // MARK: Text mode

    func overlayToggledTextMode() {
        guard state == .selecting else { return }
        textMode.toggle()
        let mouse = WindowSource.mouseLocation()
        let hintDisplay = displayID(containing: mouse) ?? currentDisplay
        for (id, overlay) in overlays {
            overlay.overlayView.setMode(textMode ? .text : .elements, showingHint: id == hintDisplay)
        }
        if textMode {
            cancelPendingUpdates()
            readText(first: hintDisplay)
        } else {
            // Back to elements, for wherever the cursor is now.
            pointerMoved(to: mouse)
            render()
        }
    }

    /// Finds the text on every display off the main thread, the display under
    /// the cursor first. Done once per capture, and only if text mode is used.
    private func readText(first: CGDirectDisplayID?) {
        let session = session
        let ordered = frames.values.sorted { a, _ in a.displayID == first }
        for frame in ordered where !textRequested.contains(frame.displayID) {
            textRequested.insert(frame.displayID)
            DispatchQueue.global(qos: .userInitiated).async {
                let lines = TextRecognizer.lines(in: frame.image, size: frame.geometry.frame.size) ?? []
                DispatchQueue.main.async {
                    guard self.session == session, self.state == .selecting else { return }
                    self.textLines[frame.displayID] = lines
                    let overlay = self.overlays[frame.displayID]
                    overlay?.overlayView.setTextLines(lines, showingHint: overlay?.isKeyWindow == true)
                }
            }
        }
    }

    func overlay(_ displayID: CGDirectDisplayID, copiedText text: String) {
        guard state == .selecting else { return }
        let screen = frames[displayID]?.screen
        Log.info("copied \(text.count) characters of text")
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        end()
        onTextCopied?(text, screen)
    }
}
