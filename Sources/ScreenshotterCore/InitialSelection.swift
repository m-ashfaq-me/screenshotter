import CoreGraphics
import Foundation

/// How the starting selection is chosen: every candidate gets a score for
/// how likely it is to be the thing someone wants a picture of, and the
/// highest wins. Ties go to the smaller candidate.
///
/// People screenshot self-contained pieces of content (a card, a message, an
/// image, a table, a dialog, a code block), not the label or button the
/// cursor happens to be on, and rarely the whole window when there is
/// something meaningful inside it. The score encodes that with four parts:
///
/// - **Size** relative to the window: no penalty in a middle band, a growing
///   penalty for tiny pieces and for anything nearly as large as the window.
/// - **Role**, from the accessibility tree: content roles up, controls down.
/// - **Shape**: thin strips are rarely what anyone wants.
/// - **Evidence**: a visible edge (the visual source) and agreement between
///   two detectors make a rectangle more likely to be a real unit.
/// - **Lists**: an item of a list or grid (an inbox row, a card) is the unit
///   people capture there. It gets a bonus and is exempt from the strip and
///   thin penalties, since rows are thin strips by nature.
///
/// The window and the display are always scored low, so they are chosen
/// only when nothing inside the window is a reasonable pick.
public struct SelectionScoring: Equatable, Sendable {
    /// Fractions of the reference (window) area with no size penalty.
    public var sweetSpot: ClosedRange<CGFloat> = 0.03...0.40
    /// Penalty per factor of ten below the sweet spot.
    public var tinyPenalty: CGFloat = 1.5
    /// Penalty per factor of ten above the sweet spot.
    public var largePenalty: CGFloat = 2.5
    /// Shorter sides below this (points) look like a single line of text.
    public var thinSide: CGFloat = 24
    public var thinPenalty: CGFloat = 0.4
    /// Aspect ratios above this are strips.
    public var stripRatio: CGFloat = 8
    /// Penalty per doubling of the aspect ratio beyond `stripRatio`.
    public var stripPenalty: CGFloat = 0.4
    /// Bonus when two detectors found the same rectangle.
    public var confirmedBonus: CGFloat = 0.4
    /// Bonus for a rectangle with a visible edge.
    public var visualBonus: CGFloat = 0.15
    /// Bonus for an item of a list or grid.
    public var listItemBonus: CGFloat = 0.6
    /// Fixed scores for the window and the display. The window's sits below
    /// a reasonable element and above tiny controls.
    public var windowScore: CGFloat = -1.3
    public var displayScore: CGFloat = -2.0
    /// Score added for each accessibility role. Roles not listed add 0.
    public var roleWeights: [String: CGFloat] = SelectionScoring.defaultRoleWeights

    public init() {}

    public static let defaultRoleWeights: [String: CGFloat] = [
        // Content people capture.
        "AXImage": 0.8,
        "AXSheet": 0.8,
        "AXPopover": 0.6,
        "AXMenu": 0.6,
        "AXTable": 0.6,
        "AXOutline": 0.5,
        "AXList": 0.4,
        "AXRow": 0.4,
        "AXTextArea": 0.3,
        "AXGroup": 0.3,
        "AXCell": 0.2,
        "AXBrowser": 0.2,
        "AXToolbar": 0.2,
        "AXScrollArea": 0.1,
        "AXWebArea": 0.1,
        // Layout containers: rarely the subject themselves.
        "AXSplitGroup": -0.2,
        "AXLayoutArea": -0.1,
        // Controls and text runs.
        "AXHeading": -0.3,
        "AXButton": -0.4,
        "AXTextField": -0.4,
        "AXComboBox": -0.4,
        "AXStaticText": -0.5,
        "AXLink": -0.5,
        "AXCheckBox": -0.5,
        "AXRadioButton": -0.5,
        "AXPopUpButton": -0.5,
        "AXMenuButton": -0.5,
        "AXMenuItem": -0.5,
        "AXMenuBarItem": -0.5,
        "AXSlider": -0.5,
        "AXIncrementor": -0.6,
        "AXDisclosureTriangle": -0.8,
        "AXSplitter": -0.8,
        "AXScrollBar": -0.8,
        "AXValueIndicator": -0.8,
    ]

    /// The score of `candidate` when the window (or, without one, the
    /// display) has area `reference`.
    public func score(_ candidate: Candidate, reference: CGFloat) -> CGFloat {
        if candidate.sources.contains(.display) { return displayScore }
        if candidate.sources.contains(.window) { return windowScore }

        let rect = candidate.rect
        guard rect.width > 0, rect.height > 0, reference > 0 else { return -.infinity }
        var score: CGFloat = 0

        let fraction = candidate.area / reference
        if fraction < sweetSpot.lowerBound {
            score -= tinyPenalty * log10(sweetSpot.lowerBound / fraction)
        } else if fraction > sweetSpot.upperBound {
            score -= largePenalty * log10(fraction / sweetSpot.upperBound)
        }

        if candidate.isListItem {
            score += listItemBonus
        } else {
            let short = min(rect.width, rect.height)
            if short < thinSide { score -= thinPenalty }
            let ratio = max(rect.width, rect.height) / short
            if ratio > stripRatio { score -= stripPenalty * log2(ratio / stripRatio) }
        }

        if let role = candidate.role { score += roleWeights[role] ?? 0 }

        if candidate.sources.confirmationCount >= 2 { score += confirmedBonus }
        if candidate.sources.contains(.visual) { score += visualBonus }
        return score
    }
}

extension CandidatePool {
    /// The area sizes are judged against: the window under the cursor, or
    /// the largest candidate when there is no window.
    var referenceArea: CGFloat {
        candidates.last(where: { $0.sources.contains(.window) })?.area ?? candidates.last?.area ?? 0
    }

    /// Every candidate's score, in `candidates` order.
    public func initialScores(_ scoring: SelectionScoring = SelectionScoring()) -> [CGFloat] {
        let reference = referenceArea
        return candidates.map { scoring.score($0, reference: reference) }
    }

    /// The highest-scoring candidate. Ties go to the smaller one.
    public func initialIndex(_ scoring: SelectionScoring) -> Int? {
        var best: (index: Int, score: CGFloat)?
        for (i, score) in initialScores(scoring).enumerated() where score > (best?.score ?? -.infinity) {
            best = (i, score)
        }
        return best?.index ?? (candidates.isEmpty ? nil : candidates.count - 1)
    }
}
