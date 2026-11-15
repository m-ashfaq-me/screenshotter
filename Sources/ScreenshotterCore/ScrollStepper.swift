import CoreGraphics

/// Turns raw scroll events into discrete dial steps.
///
/// A mouse wheel sends one event per notch, so each notch is a step. A trackpad
/// sends a stream of small deltas followed by a long momentum tail; the deltas
/// are accumulated and one step is emitted per `trackpadThreshold`, and the
/// momentum tail is ignored so one swipe is not ten steps.
public struct ScrollStepper: Equatable, Sendable {
    /// Points of trackpad travel per step.
    public var trackpadThreshold: CGFloat = 36
    /// Lines of wheel travel per step.
    public var wheelThreshold: CGFloat = 1

    private var accumulated: CGFloat = 0

    public init() {}

    /// - Parameters:
    ///   - delta: positive means "grow".
    ///   - isPrecise: true for trackpads and other pixel-precise devices.
    ///   - gestureBegan: true on the first event of a trackpad gesture.
    ///   - isMomentum: true while the system is coasting after the fingers lift.
    /// - Returns: number of steps to take. Positive is larger, negative smaller.
    public mutating func feed(delta: CGFloat, isPrecise: Bool, gestureBegan: Bool = false, isMomentum: Bool = false) -> Int {
        if isMomentum { return 0 }
        if gestureBegan { accumulated = 0 }
        guard delta != 0, delta.isFinite else { return 0 }
        if accumulated != 0, (accumulated > 0) != (delta > 0) { accumulated = 0 }
        accumulated += delta

        if isPrecise {
            let steps = Int(accumulated / trackpadThreshold)
            accumulated -= CGFloat(steps) * trackpadThreshold
            return steps
        }
        if abs(accumulated) >= wheelThreshold {
            let step = accumulated > 0 ? 1 : -1
            accumulated = 0
            return step
        }
        return 0
    }

    public mutating func reset() { accumulated = 0 }
}
