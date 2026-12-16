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
    /// Text mode: the user copied text from the frozen screen. The last
    /// argument is true when the capture ended with it, false when the
    /// overlay is still open.
    var onTextCopied: ((String, NSScreen?, Bool) -> Void)?
    var onNeedsPermissions: (() -> Void)?
    /// Called before the screen is frozen, to get our own windows out of the
    /// way. Returns true when one was on screen, so the frame must leave it out.
    var willBegin: (() -> Bool)?
    /// Called once the overlay is gone, whether or not anything was captured.
    /// A capture, if there is one, follows through `onCapture`.
    var didEnd: (() -> Void)?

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
    private var stepper = CaptureController.makeStepper()
    private var pinch = PinchStepper()

    // A two-finger swipe on a trackpad: up and down resize, sideways moves
    // to the neighbouring box, like the arrow keys. Each gesture does one or
    // the other, decided by its first few points of travel.
    private enum ScrollAxis { case vertical, horizontal }
    private var scrollAxis: ScrollAxis?
    private var scrollTravel: CGSize = .zero
    private var mover = CaptureController.makeMover()
    /// Travel before a gesture's axis is decided.
    private static let axisSlack: CGFloat = 6
    /// True once the dial has bumped against its end, until it moves again,
    /// so a long swipe at the end is one bump and not a buzz.
    private var bumpedAtEnd = false

    /// Resizing: the first step of a swipe comes quickly, further ones take
    /// twice the travel, so a flick is one step and a full swipe a few.
    private static func makeStepper() -> ScrollStepper {
        var stepper = ScrollStepper()
        stepper.trackpadThreshold = 28
        stepper.trackpadRepeatThreshold = 56
        return stepper
    }

    /// Moving takes more travel than resizing: each move jumps a whole box.
    private static func makeMover() -> ScrollStepper {
        var stepper = ScrollStepper()
        stepper.trackpadThreshold = 45
        stepper.trackpadRepeatThreshold = 90
        return stepper
    }
    private var navigationRequested = 0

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

    // The chip on the selection: − and + and the Text button. It appears
    // once the box has stayed put for a moment, so it does not trail the box
    // around while the pointer sweeps the screen. Scrolling shows it at once.
    private static let chipDelay: TimeInterval = 0.3
    private var chipVisible = false
    private var chipTimer: DispatchWorkItem?
    /// Where the pointer was when − or + was clicked. The click resizes the
    /// box and so moves the chip from under the pointer; without this the
    /// next twitch of the mouse would pick whatever is there instead. The
    /// box holds until the pointer enters it or moves clearly away.
    private var pinPoint: CGPoint?
    private static let pinRadius: CGFloat = 60

    /// The box as the user dragged it by its edges, in global points. It
    /// replaces the selection's rectangle and stops following the pointer
    /// until the box is stepped (scroll, pinch, a dot) or moved with the
    /// arrow keys. A click captures it as it is; text mode reads inside it.
    private var customBox: CGRect? {
        // Any other box, a drag or back to an element, ends a run of items.
        didSet { if let run, customBox != run.bounds { self.run = nil } }
    }
    /// Several list items selected with Shift and the arrow keys. Its
    /// bounds are the custom box.
    private var run: ItemRun?
    /// Where `=` and `−` have been, so they retrace their steps.
    private var zoomTrail = ZoomTrail()

    // Text mode (T): select text inside the focused box instead of capturing
    // it. The box stays where it was when T was pressed; scrolling resizes it.
    private var textMode = false
    private var textDisplay: CGDirectDisplayID?
    /// Text already read this capture, by box (pixels on its display), so
    /// stepping back to a box does not read it again.
    private var textCache: [TextKey: [TextLine]] = [:]
    private var textRequest = 0
    /// Pending while scrolling settles on a box, so a spin of the wheel
    /// reads one box, not every box on the way.
    private var textRead: DispatchWorkItem?
    private static let textReadDelay: TimeInterval = 0.12

    private struct TextKey: Hashable {
        var display: CGDirectDisplayID
        var x, y, width, height: Int
    }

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
        let hidOwnWindows = willBegin?() ?? false

        accessibility.wakesLazyTrees = settings.wakeLazyAccessibility
        accessibilityAllowed = Permissions.hasAccessibility
        windows = WindowSource.snapshot()
        displayBounds = WindowSource.displays().map(\.frame)

        Task { @MainActor in
            do {
                let grabbed = try await self.grabber.grabAll(leavingOutOwnWindows: hidOwnWindows)
                guard self.state == .grabbing, self.session == session else { return }
                self.present(grabbed, started: started)
            } catch {
                guard self.session == session else { return }
                self.state = .idle
                self.didEnd?()
                Log.info("capture failed: \(error.localizedDescription)")
                if Permissions.hasScreenRecording { NSSound.beep() } else { self.onNeedsPermissions?() }
            }
        }
    }

    private func present(_ grabbed: [DisplayFrame], started: CFAbsoluteTime) {
        guard !grabbed.isEmpty else {
            state = .idle
            didEnd?()
            return
        }
        state = .selecting
        stepper = Self.makeStepper()
        mover = Self.makeMover()
        scrollAxis = nil
        scrollTravel = .zero
        bumpedAtEnd = false
        pinch = PinchStepper()
        level = nil
        textMode = false
        customBox = nil
        selectedIndex = nil
        currentWindow = nil
        accessibilityCandidates = []
        visualCandidates = []
        cancelPendingUpdates()
        hideChip()
        shownRect = nil
        zoomTrail = ZoomTrail()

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
        guard state == .selecting, !textMode, customBox == nil, let display = displayID(containing: point) else { return }
        if let pin = pinPoint {
            let inBox = shownRect?.contains(point) ?? false
            guard inBox || hypot(point.x - pin.x, point.y - pin.y) > Self.pinRadius else { return }
            pinPoint = nil
        }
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

    private func hideChip() {
        chipTimer?.cancel()
        chipTimer = nil
        chipVisible = false
        pinPoint = nil
    }

    /// Tells each overlay what its chip shows, on the display that has the
    /// selection, and hides it elsewhere.
    private func pushChip() {
        var chip: SelectionChip.State?
        if let index = selectedIndex, pool.candidates.indices.contains(index) {
            let box = customBox ?? shownRect ?? pool.candidates[index].rect
            chip = SelectionChip.State(
                canGrow: zoomTrail.parentToRevisit(from: box) != nil || pool.step(from: index, .larger) != index
            )
        }
        for (id, overlay) in overlays {
            overlay.overlayView.setChip(chipVisible && id == currentDisplay ? chip : nil)
        }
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
        // The box is fixed in text mode and once dragged to a size. Data that
        // arrives late for the spot under the cursor must not move it.
        guard !textMode, customBox == nil else { return }
        guard let display = currentDisplay, let frame = frames[display] else { return }
        let displayRect = frame.geometry.frame
        let raw = Self.rawCandidates(
            display: displayRect, window: currentWindow,
            accessibility: accessibilityCandidates, visual: visualCandidates
        )

        let previous = selectedIndex.flatMap { pool.candidates.indices.contains($0) ? pool.candidates[$0] : nil }
        pool = CandidatePool(raw, cursor: cursor, bounds: displayRect)
        guard let level else {
            selectedIndex = pool.initialIndex
            if let index = selectedIndex {
                let c = pool.candidates[index]
                Log.info(String(format: "first selection: %@ %@ %.0fx%.0f, score %.2f, %d of %d candidates",
                                c.sources.names.joined(separator: "+"), c.role ?? "-", c.rect.width, c.rect.height,
                                Double(pool.initialScores()[index]), index + 1, pool.candidates.count))
            }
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

    /// Everything known about one point, before the pool's rules apply.
    private nonisolated static func rawCandidates(
        display: CGRect, window: WindowRecord?, accessibility: [Candidate], visual: [Candidate]
    ) -> [Candidate] {
        var raw: [Candidate] = [Candidate(rect: display, sources: .display, label: "Display")]
        if let window {
            raw.append(Candidate(rect: window.bounds, sources: .window, label: window.ownerName))
            // A scroll view's content can be far larger than its window.
            for candidate in accessibility {
                let visible = candidate.rect.intersection(window.bounds)
                if !visible.isNull {
                    var clipped = candidate
                    clipped.rect = visible
                    raw.append(clipped)
                }
            }
        }
        raw.append(contentsOf: visual)
        return raw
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

    /// Shows the pool's selection now, ending any dwell. `showingChip` puts
    /// the chip up at once (a scroll step); otherwise a box that moved gets
    /// its chip after `chipDelay`.
    private func render(showingChip: Bool = false) {
        dwell?.cancel()
        dwell = nil
        dwellRect = nil
        let shown = selectedIndex.flatMap { pool.candidates.indices.contains($0) ? pool.candidates[$0] : nil }
        let moved = switch (shownRect, shown?.rect) {
        case (nil, nil): false
        case let (old?, new?): !Self.isSame(old, new)
        default: true
        }
        shownRect = shown?.rect
        if showingChip || textMode || customBox != nil {
            chipTimer?.cancel()
            chipTimer = nil
            chipVisible = shown != nil
        } else if moved {
            hideChip()
            if shown != nil {
                let item = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.state == .selecting else { return }
                        self.chipTimer = nil
                        self.chipVisible = true
                        self.pushChip()
                    }
                }
                chipTimer = item
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.chipDelay, execute: item)
            }
        }
        defer { pushChip() }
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
                text += String(format: "  score %.2f", Double(pool.initialScores()[index]))
                label = text + "  [\(index + 1)/\(pool.candidates.count)]"
            }
            overlay.overlayView.setDebugCandidates(
                settings.showDebugCandidates ? pool.candidates : [],
                displayOrigin: frame.geometry.frame.origin
            )
            let rect = customBox ?? candidate.rect
            overlay.overlayView.setSelection(Geometry.localRect(fromGlobal: rect, in: frame.geometry), label: label)
        }
    }

    private func step(_ direction: StepDirection, count: Int = 1) {
        guard state == .selecting, var index = selectedIndex else { return }
        for _ in 0..<count { index = pool.step(from: index, direction) }
        guard index != selectedIndex else {
            // The end of the dial: the outline bounces, with a firmer tap
            // than a step's, once.
            if let display = currentDisplay { overlays[display]?.overlayView.bounce(direction) }
            if !bumpedAtEnd {
                bumpedAtEnd = true
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            }
            return
        }
        bumpedAtEnd = false
        select(index: index)
    }

    /// Goes to one candidate of the pool as a deliberate change of size: a
    /// scroll step, or a click on one of the chip's dots.
    private func select(index: Int) {
        customBox = nil
        selectedIndex = index
        level = pool.candidates[index].rect.size
        // A light trackpad tick per step, like a detent on a dial. Does
        // nothing on hardware without haptics.
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        render(showingChip: true)
        if textMode { readText(after: Self.textReadDelay) }
    }

    // MARK: Arrow keys

    /// What the search for a neighbour found at one probe point.
    private struct Neighbour {
        var candidate: Candidate
        var window: WindowRecord?
        var accessibility: [Candidate]
    }

    /// How long a search may run. A probe costs an accessibility query, and
    /// a direction with nothing in it would otherwise try every probe.
    private static let navigationBudget: CFTimeInterval = 0.3

    /// Moves the selection to the nearest box in `direction` at the current
    /// level. The search runs on the accessibility queue; the pointer is then
    /// put in the middle of the new box, so that hovering carries on from
    /// there and a click captures what the box shows.
    /// From the chip, the pointer stays on the chip so it can be clicked
    /// again, and the box is pinned until the pointer leaves.
    private func move(_ direction: MoveDirection, fromChip: Bool = false) {
        guard state == .selecting, !textMode,
              let display = currentDisplay, let frame = frames[display],
              let index = selectedIndex, pool.candidates.indices.contains(index)
        else { return }
        var current = pool.candidates[index]
        if let customBox { current.rect = customBox }
        let reference = level ?? current.rect.size
        let displayRect = frame.geometry.frame
        let probes = NeighbourSearch.probes(from: current.rect, direction, within: displayRect)
        guard !probes.isEmpty else { return }

        navigationRequested += 1
        let request = navigationRequested
        let session = session
        let windows = windows, displayBounds = displayBounds
        let visualSource = visualSources[display]
        let accessibility = accessibility
        let allowed = accessibilityAllowed
        let pid = getpid()

        accessibility.perform {
            let started = CFAbsoluteTimeGetCurrent()
            var best: (neighbour: Neighbour, score: CGFloat)?
            for (step, point) in probes.enumerated() {
                let window = WindowPicker.topmost(at: point, in: windows, displays: displayBounds, excluding: pid)
                let chain = allowed ? window.map { accessibility.chain(pid: $0.pid, at: point) } ?? [] : []
                let raw = Self.rawCandidates(
                    display: displayRect, window: window,
                    accessibility: chain, visual: visualSource?.candidates(at: point) ?? []
                )
                let pool = CandidatePool(raw, cursor: point, bounds: displayRect)
                if let match = NeighbourSearch.match(in: pool, from: current, level: reference) {
                    let score = match.distance + CGFloat(step) * NeighbourSearch.distancePenalty
                    if score < (best?.score ?? .infinity) {
                        best = (Neighbour(candidate: match.candidate, window: window, accessibility: chain), score)
                    }
                    if match.distance <= NeighbourSearch.goodMatch { break }
                }
                if CFAbsoluteTimeGetCurrent() - started > Self.navigationBudget { break }
            }
            let found = best?.neighbour
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.session == session, self.state == .selecting, !self.textMode,
                          request == self.navigationRequested, let found
                    else { return }
                    self.select(found, on: display, warp: !fromChip)
                    if fromChip { self.pinPoint = WindowSource.mouseLocation() }
                }
            }
        }
    }

    // MARK: = and −

    /// Keyboard zoom. `=` goes to the parent, as a scroll step would. `−`
    /// goes to the first child in reading order rather than toward the
    /// pointer, which from the keyboard is usually somewhere else. Either
    /// one retraces the last steps first: out and back in returns to the
    /// child it left. Text mode keeps the plain dial.
    /// From the chip, the pointer stays on the chip so it can be clicked
    /// again, and the box is pinned until the pointer leaves.
    private func zoom(_ direction: StepDirection, fromChip: Bool = false) {
        guard state == .selecting, !textMode,
              let index = selectedIndex, pool.candidates.indices.contains(index)
        else {
            step(direction)
            if fromChip { pinPoint = WindowSource.mouseLocation() }
            return
        }
        var current = pool.candidates[index]
        current.rect = customBox ?? shownRect ?? current.rect

        switch direction {
        case .larger:
            if let parent = zoomTrail.parentToRevisit(from: current.rect) {
                return look(at: [CGPoint(x: parent.rect.midX, y: parent.rect.midY)], from: current, direction, fromChip: fromChip) { _ in parent }
            }
            step(.larger)
            if fromChip { pinPoint = WindowSource.mouseLocation() }
            if let new = selectedIndex, pool.candidates.indices.contains(new), !Self.isSame(pool.candidates[new].rect, current.rect) {
                zoomTrail.zoomedOut(from: current, to: pool.candidates[new])
            }
        case .smaller:
            if let child = zoomTrail.childToRevisit(from: current.rect) {
                return look(at: [CGPoint(x: child.rect.midX, y: child.rect.midY)], from: current, direction, fromChip: fromChip) { _ in child }
            }
            let parent = current.rect
            look(at: ChildSearch.probes(in: parent), from: current, direction, fromChip: fromChip) { ChildSearch.child(in: $0, of: parent) }
        }
    }

    /// Looks at `points` in order on the accessibility queue, builds the pool
    /// at each, and goes to the first candidate `pick` returns there.
    /// Nothing found: the outline bounces.
    private func look(
        at points: [CGPoint], from current: Candidate, _ direction: StepDirection, fromChip: Bool = false,
        pick: @escaping (CandidatePool) -> Candidate?
    ) {
        guard let display = currentDisplay, let frame = frames[display], !points.isEmpty else {
            return bounceAtEnd(direction)
        }
        cancelPendingUpdates()
        navigationRequested += 1
        let request = navigationRequested
        let session = session
        let windows = windows, displayBounds = displayBounds
        let visualSource = visualSources[display]
        let accessibility = accessibility
        let allowed = accessibilityAllowed
        let pid = getpid()
        let displayRect = frame.geometry.frame

        accessibility.perform {
            let started = CFAbsoluteTimeGetCurrent()
            var found: Neighbour?
            for point in points {
                let window = WindowPicker.topmost(at: point, in: windows, displays: displayBounds, excluding: pid)
                let chain = allowed ? window.map { accessibility.chain(pid: $0.pid, at: point) } ?? [] : []
                let raw = Self.rawCandidates(
                    display: displayRect, window: window,
                    accessibility: chain, visual: visualSource?.candidates(at: point) ?? []
                )
                if let candidate = pick(CandidatePool(raw, cursor: point, bounds: displayRect)) {
                    found = Neighbour(candidate: candidate, window: window, accessibility: chain)
                    break
                }
                if CFAbsoluteTimeGetCurrent() - started > Self.zoomBudget { break }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.session == session, self.state == .selecting, !self.textMode,
                          request == self.navigationRequested
                    else { return }
                    guard let found else { return self.bounceAtEnd(direction) }
                    var trail = self.zoomTrail
                    self.select(found, on: display, asZoom: true, warp: !fromChip)
                    if fromChip { self.pinPoint = WindowSource.mouseLocation() }
                    guard let index = self.selectedIndex, self.pool.candidates.indices.contains(index) else { return }
                    let shown = self.pool.candidates[index]
                    switch direction {
                    case .smaller: trail.zoomedIn(from: current, to: shown)
                    case .larger: trail.zoomedOut(from: current, to: shown)
                    }
                    self.zoomTrail = trail
                }
            }
        }
    }

    /// How long `−` may look for a first child. Each probe costs an
    /// accessibility query; a box with nothing inside would try them all.
    private static let zoomBudget: CFTimeInterval = 0.4

    // MARK: Shift and the arrow keys

    /// Grows or shrinks a run of list items: the next row below or above,
    /// or the next card beside. The first press starts the run from the box
    /// on screen. The run becomes the custom box, so it stays put while the
    /// pointer moves, and a click captures all of it.
    private func extend(_ direction: MoveDirection) {
        guard state == .selecting, !textMode,
              let display = currentDisplay, let frame = frames[display],
              let index = selectedIndex, pool.candidates.indices.contains(index)
        else { return }
        cancelPendingUpdates()
        var run = self.run ?? ItemRun(anchor: customBox ?? shownRect ?? pool.candidates[index].rect)

        switch run.change(for: direction) {
        case .none:
            bounceAtEnd()
        case .shrink:
            run.shrink(direction)
            apply(run)
        case let .grow(edge):
            let displayRect = frame.geometry.frame
            let probes = NeighbourSearch.probes(from: edge, direction, within: displayRect, limit: 8)
            guard !probes.isEmpty else { return bounceAtEnd() }
            navigationRequested += 1
            let request = navigationRequested
            let session = session
            let windows = windows, displayBounds = displayBounds
            let visualSource = visualSources[display]
            let accessibility = accessibility
            let allowed = accessibilityAllowed
            let pid = getpid()

            accessibility.perform {
                let started = CFAbsoluteTimeGetCurrent()
                var found: CGRect?
                for point in probes {
                    let window = WindowPicker.topmost(at: point, in: windows, displays: displayBounds, excluding: pid)
                    let chain = allowed ? window.map { accessibility.chain(pid: $0.pid, at: point) } ?? [] : []
                    let raw = Self.rawCandidates(
                        display: displayRect, window: window,
                        accessibility: chain, visual: visualSource?.candidates(at: point) ?? []
                    )
                    found = run.next(in: CandidatePool(raw, cursor: point, bounds: displayRect), beyond: edge, direction)
                    if found != nil || CFAbsoluteTimeGetCurrent() - started > Self.navigationBudget { break }
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self.session == session, self.state == .selecting, !self.textMode,
                              request == self.navigationRequested
                        else { return }
                        guard let found else { return self.bounceAtEnd() }
                        run.add(found, direction)
                        self.apply(run)
                    }
                }
            }
        }
    }

    private func apply(_ run: ItemRun) {
        self.run = run
        customBox = run.bounds
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        render(showingChip: true)
    }

    /// Nothing more that way: the outline bounces, with a firm tap.
    private func bounceAtEnd(_ direction: StepDirection = .larger) {
        if let display = currentDisplay { overlays[display]?.overlayView.bounce(direction) }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    private func select(_ neighbour: Neighbour, on display: CGDirectDisplayID, asZoom: Bool = false, warp: Bool = true) {
        guard let frame = frames[display] else { return }
        let displayRect = frame.geometry.frame
        let target = neighbour.candidate
        let centre = CGPoint(x: target.rect.midX, y: target.rect.midY)

        cancelPendingUpdates()
        customBox = nil
        // Answers still on their way for where the pointer was are now stale.
        accessibilityRequested += 1
        accessibilityApplied = accessibilityRequested

        cursor = centre
        currentDisplay = display
        currentWindow = neighbour.window
        accessibilityCandidates = neighbour.accessibility
        visualCandidates = visualSources[display]?.candidates(at: centre) ?? []
        let raw = Self.rawCandidates(
            display: displayRect, window: currentWindow,
            accessibility: accessibilityCandidates, visual: visualCandidates
        )
        pool = CandidatePool(raw, cursor: centre, bounds: displayRect, keeping: target)
        selectedIndex = pool.index(matching: target.rect) ?? pool.index(nearestInSize: target.rect.size)

        if warp {
            // Global points are Quartz display coordinates, which is what this takes.
            CGWarpMouseCursorPosition(centre)
            CGAssociateMouseAndMouseCursorPosition(1)   // no pause before the mouse moves again
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        if asZoom, let index = selectedIndex {
            // A change of size, like a scroll step: hovering carries on at it.
            level = pool.candidates[index].rect.size
            bumpedAtEnd = false
        }
        // From the chip, the chip stays up: the pointer is on it.
        render(showingChip: asZoom || !warp)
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
        // The box on screen, which is what the user clicked on. The pool can
        // be a step ahead of it, waiting out the hover dwell.
        let rect = customBox ?? shownRect ?? pool.candidates[index].rect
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
        hideChip()
        shownRect = nil
        zoomTrail = ZoomTrail()
        frames.removeAll()
        visualSources.removeAll()
        textMode = false
        textDisplay = nil
        customBox = nil
        textCache.removeAll()
        textRead?.cancel()
        textRead = nil
        windows.removeAll()
        accessibilityCandidates.removeAll()
        visualCandidates.removeAll()
        pool = CandidatePool([], cursor: .zero)
        selectedIndex = nil
        currentDisplay = nil
        currentWindow = nil
        // Windows and displays may have changed while we were busy.
        grabber.prefetch()
        didEnd?()
    }

    // MARK: OverlayDelegate

    func overlay(_ displayID: CGDirectDisplayID, pointerMovedTo local: CGPoint) {
        guard let frame = frames[displayID] else { return }
        pointerMoved(to: Geometry.globalPoint(fromLocal: local, in: frame.geometry))
    }

    func overlayScrolled(_ event: NSEvent) {
        // The same physical gesture whether or not natural scrolling is on:
        // "grow" is the wheel away from you, or two fingers up; the box moves
        // the way the fingers do.
        var dx = event.scrollingDeltaX
        var dy = event.scrollingDeltaY
        if event.isDirectionInvertedFromDevice {
            dx = -dx
            dy = -dy
        }
        dx = -dx   // device deltas are positive leftwards; positive is now "right"
        let precise = event.hasPreciseScrollingDeltas
        let began = event.phase.contains(.began)
        let momentum = !event.momentumPhase.isEmpty

        var beganOnAxis = began
        if !precise {
            // A wheel: each event stands alone. A tilt wheel, or shift with
            // the wheel, scrolls sideways.
            scrollAxis = abs(dx) > abs(dy) ? .horizontal : .vertical
        } else {
            if began {
                scrollAxis = nil
                scrollTravel = .zero
            }
            if momentum { return }
            if scrollAxis == nil {
                scrollTravel.width += dx
                scrollTravel.height += dy
                guard max(abs(scrollTravel.width), abs(scrollTravel.height)) >= Self.axisSlack else { return }
                // Sideways has to be clearly sideways: resizing is the
                // common gesture and a swipe up is rarely straight.
                scrollAxis = abs(scrollTravel.width) > abs(scrollTravel.height) * 1.5 ? .horizontal : .vertical
                // The travel so far counts towards the first step.
                dx = scrollTravel.width
                dy = scrollTravel.height
                beganOnAxis = true
            }
        }

        switch scrollAxis {
        case .horizontal:
            let moves = mover.feed(delta: dx, isPrecise: precise, gestureBegan: beganOnAxis, isMomentum: momentum)
            if moves != 0 { move(moves > 0 ? .right : .left) }
        case .vertical, nil:
            let delta = settings.invertScroll ? -dy : dy
            let steps = stepper.feed(delta: delta, isPrecise: precise, gestureBegan: beganOnAxis, isMomentum: momentum)
            if steps != 0 { step(steps > 0 ? .larger : .smaller, count: abs(steps)) }
        }
    }

    func overlayConfirmed() { confirm() }
    func overlayCancelled() { cancel() }
    func overlayStepped(_ direction: StepDirection) { zoom(direction) }
    func overlayMoved(_ direction: MoveDirection) { move(direction) }
    func overlayExtended(_ direction: MoveDirection) { extend(direction) }

    func overlayPinched(magnification: CGFloat, gestureBegan: Bool) {
        guard state == .selecting else { return }
        if gestureBegan { Log.info("pinch began") }
        let steps = pinch.feed(magnification: magnification, gestureBegan: gestureBegan)
        if steps != 0 { step(steps > 0 ? .larger : .smaller, count: abs(steps)) }
    }

    func overlayChipMoved(_ direction: MoveDirection) {
        move(direction, fromChip: true)
    }

    func overlayChipZoomed(_ direction: StepDirection) {
        zoom(direction, fromChip: true)
    }

    /// The pointer is on the chip or the box's edge: whatever was about to
    /// move the box (a hover dwell, an accessibility answer on its way) is
    /// dropped, and the pool goes back to the box on screen.
    func overlayPointerHoldsBox() {
        guard state == .selecting else { return }
        cancelPendingUpdates()
        accessibilityRequested += 1
        accessibilityApplied = accessibilityRequested
        if let shown = shownRect, let index = pool.index(matching: shown) { selectedIndex = index }
    }

    func overlayToggledDebug() {
        settings.showDebugCandidates.toggle()
        render()
    }

    // MARK: Text mode

    func overlayToggledTextMode() {
        guard state == .selecting else { return }
        textMode.toggle()
        let mouse = WindowSource.mouseLocation()
        textRead?.cancel()
        textRead = nil
        textRequest += 1

        guard textMode else {
            textDisplay = nil
            for (id, overlay) in overlays {
                overlay.overlayView.setMode(.elements, showingHint: id == (displayID(containing: mouse) ?? currentDisplay))
            }
            // Back to elements with the same box. It follows the pointer
            // again from the next move; not from here, because the pointer
            // may be on the chip's button and not on anything to select.
            render()
            return
        }

        // The box on screen is the one the text comes from, even if the pool
        // has already moved on and is waiting out the hover dwell.
        cancelPendingUpdates()
        if let shown = shownRect, let index = pool.index(matching: shown) { selectedIndex = index }
        if currentDisplay == nil { currentDisplay = displayID(containing: mouse) }
        textDisplay = currentDisplay
        for (id, overlay) in overlays {
            overlay.overlayView.setMode(.text, showingHint: false)
            // Text is read on one display only: the one with the box.
            if id != textDisplay { overlay.overlayView.setTextLines([], showingHint: false) }
        }
        render()
        readText(after: 0)
    }

    /// The box text is read from, in global points: the selection, or the
    /// whole display when nothing is selected.
    private func textBox(on frame: DisplayFrame) -> CGRect {
        if let customBox { return customBox }
        if let index = selectedIndex, pool.candidates.indices.contains(index) {
            return pool.candidates[index].rect
        }
        return frame.geometry.frame
    }

    /// Reads the text inside the focused box, off the main thread, and hands
    /// it to that display's overlay. Only the box is read: it is quicker than
    /// the whole screen, and a selection cannot run into what is beside it.
    private func readText(after delay: TimeInterval) {
        textRead?.cancel()
        textRead = nil
        textRequest += 1
        guard textMode, let display = textDisplay, let frame = frames[display], let overlay = overlays[display] else { return }

        let pixels = Geometry.pixelRect(fromGlobal: textBox(on: frame), in: frame.geometry)
        let key = TextKey(
            display: display, x: Int(pixels.minX), y: Int(pixels.minY), width: Int(pixels.width), height: Int(pixels.height)
        )
        if let known = textCache[key] {
            overlay.overlayView.setTextLines(known, showingHint: true)
            return
        }
        overlay.overlayView.setTextLines(nil, showingHint: true)   // "Reading text…"
        guard pixels.width >= 1, pixels.height >= 1, let crop = frame.image.cropping(to: pixels) else {
            overlay.overlayView.setTextLines([], showingHint: true)
            return
        }

        let request = textRequest
        let session = session
        let scale = frame.geometry.scale
        let item = DispatchWorkItem { [weak self] in
            DispatchQueue.global(qos: .userInitiated).async {
                // Boxes come back in points within the crop; move them to
                // where the crop sits on the display.
                let size = CGSize(width: pixels.width / scale, height: pixels.height / scale)
                let offset = CGPoint(x: pixels.minX / scale, y: pixels.minY / scale)
                let lines = (TextRecognizer.lines(in: crop, size: size) ?? []).map { line in
                    TextLine(
                        rect: line.rect.offsetBy(dx: offset.x, dy: offset.y),
                        words: line.words.map { TextFragment(text: $0.text, rect: $0.rect.offsetBy(dx: offset.x, dy: offset.y)) }
                    )
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.session == session, self.state == .selecting else { return }
                        self.textCache[key] = lines
                        // A newer box was asked for meanwhile: keep the
                        // result, show nothing.
                        guard self.textMode, request == self.textRequest else { return }
                        self.overlays[display]?.overlayView.setTextLines(lines, showingHint: true)
                    }
                }
            }
        }
        textRead = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func overlay(_ displayID: CGDirectDisplayID, resizedBoxTo rect: CGRect) {
        guard state == .selecting, displayID == currentDisplay, let frame = frames[displayID] else { return }
        overlayPointerHoldsBox()
        customBox = Geometry.globalRect(fromLocal: rect, in: frame.geometry)
        render(showingChip: true)
        if textMode { readText(after: 0) }
    }

    func overlay(_ displayID: CGDirectDisplayID, copiedText text: String, closing: Bool) {
        guard state == .selecting else { return }
        let screen = frames[displayID]?.screen
        Log.info("copied \(text.count) characters of text\(closing ? "" : ", overlay left open")")
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        if closing { end() }
        onTextCopied?(text, screen, closing)
    }
}
