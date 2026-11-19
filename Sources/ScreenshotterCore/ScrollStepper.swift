import CoreGraphics

/// Turns raw scroll events into discrete dial steps.
///
/// A mouse wheel sends one event per notch, so each notch is a step. A trackpad
/// sends a stream of small deltas followed by a long momentum tail; the deltas
/// are accumulated and one step is emitted per `trackpadThreshold`, and the
/// momentum tail is ignored so one swipe is not ten steps. The steps after
/// the first in one gesture can be made to take more travel, so that a short
/// flick is one step and a long swipe does not run the whole dial.
public struct ScrollStepper: Equatable, Sendable {
    /// Points of trackpad travel per step.
    public var trackpadThreshold: CGFloat = 36
    /// Points of trackpad travel for each further step in the same gesture
    /// and direction. `nil` means the same as `trackpadThreshold`.
    public var trackpadRepeatThreshold: CGFloat?
    /// Lines of wheel travel per step.
    public var wheelThreshold: CGFloat = 1

    private var accumulated: CGFloat = 0
    /// Steps taken since the gesture began or last changed direction.
    private var stepsInGesture = 0
    private var growing = true

    public init() {}

    /// - Parameters:
    ///   - delta: positive means "grow".
    ///   - isPrecise: true for trackpads and other pixel-precise devices.
    ///   - gestureBegan: true on the first event of a trackpad gesture.
    ///   - isMomentum: true while the system is coasting after the fingers lift.
    /// - Returns: number of steps to take. Positive is larger, negative smaller.
    public mutating func feed(delta: CGFloat, isPrecise: Bool, gestureBegan: Bool = false, isMomentum: Bool = false) -> Int {
        if isMomentum { return 0 }
        if gestureBegan {
            accumulated = 0
            stepsInGesture = 0
        }
        guard delta != 0, delta.isFinite else { return 0 }
        if accumulated != 0, (accumulated > 0) != (delta > 0) { accumulated = 0 }
        // Turning round is a first step again, even with nothing left over.
        if growing != (delta > 0) { stepsInGesture = 0 }
        growing = delta > 0
        accumulated += delta

        if isPrecise {
            var steps = 0
            while true {
                let needed = stepsInGesture == 0 ? trackpadThreshold : (trackpadRepeatThreshold ?? trackpadThreshold)
                guard needed > 0, abs(accumulated) >= needed else { break }
                let sign: CGFloat = accumulated > 0 ? 1 : -1
                accumulated -= sign * needed
                steps += Int(sign)
                stepsInGesture += 1
            }
            return steps
        }
        if abs(accumulated) >= wheelThreshold {
            let step = accumulated > 0 ? 1 : -1
            accumulated = 0
            return step
        }
        return 0
    }

    public mutating func reset() {
        accumulated = 0
        stepsInGesture = 0
    }
}
