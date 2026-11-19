import CoreGraphics

/// Where a candidate rectangle came from. A rectangle found by several sources
/// carries all of them.
public struct CandidateSource: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// A window from the window list.
    public static let window = CandidateSource(rawValue: 1 << 0)
    /// An element from the accessibility tree.
    public static let accessibility = CandidateSource(rawValue: 1 << 1)
    /// A box found in the pixels of the frozen frame.
    public static let visual = CandidateSource(rawValue: 1 << 2)
    /// The whole display.
    public static let display = CandidateSource(rawValue: 1 << 3)

    private static let named: [(CandidateSource, String)] = [
        (.window, "window"), (.accessibility, "accessibility"),
        (.visual, "visual"), (.display, "display"),
    ]

    public var names: [String] {
        Self.named.filter { contains($0.0) }.map(\.1)
    }

    public init(names: [String]) {
        var value: CandidateSource = []
        for (source, name) in Self.named where names.contains(name) { value.insert(source) }
        self = value
    }

    /// How many independent detectors agree on this rectangle. The display is
    /// not a detector, it is always there.
    public var confirmationCount: Int {
        [CandidateSource.window, .accessibility, .visual].filter { contains($0) }.count
    }

    /// Which source's rectangle to trust when two near-identical rectangles are
    /// merged and neither is better confirmed. Accessibility frames are exact,
    /// visual boxes are accurate to about a point.
    var precision: Int {
        if contains(.accessibility) { return 3 }
        if contains(.window) { return 2 }
        if contains(.visual) { return 1 }
        return 0
    }
}

/// A rectangle the user could capture, in global points.
public struct Candidate: Equatable, Sendable {
    public var rect: CGRect
    public var sources: CandidateSource
    /// Free-form description for debugging (accessibility role, window owner).
    public var label: String?
    /// The accessibility role (`AXButton`, `AXImage`, ...) when the
    /// accessibility tree found this rectangle. The starting selection is
    /// scored on it.
    public var role: String?
    /// One item of a list or grid: siblings of the same size are lined up
    /// beside it (see `ListDetection`).
    public var isListItem: Bool

    public init(rect: CGRect, sources: CandidateSource, label: String? = nil, role: String? = nil, isListItem: Bool = false) {
        self.rect = rect
        self.sources = sources
        self.label = label
        self.role = role
        self.isListItem = isListItem
    }

    public var area: CGFloat { rect.width * rect.height }
}

extension Candidate: Codable {
    private enum CodingKeys: String, CodingKey {
        case x, y, width, height, sources, label, role, listItem
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rect = CGRect(
            x: try c.decode(CGFloat.self, forKey: .x),
            y: try c.decode(CGFloat.self, forKey: .y),
            width: try c.decode(CGFloat.self, forKey: .width),
            height: try c.decode(CGFloat.self, forKey: .height)
        )
        sources = CandidateSource(names: try c.decode([String].self, forKey: .sources))
        label = try c.decodeIfPresent(String.self, forKey: .label)
        role = try c.decodeIfPresent(String.self, forKey: .role)
        isListItem = try c.decodeIfPresent(Bool.self, forKey: .listItem) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rect.minX, forKey: .x)
        try c.encode(rect.minY, forKey: .y)
        try c.encode(rect.width, forKey: .width)
        try c.encode(rect.height, forKey: .height)
        try c.encode(sources.names, forKey: .sources)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encodeIfPresent(role, forKey: .role)
        if isListItem { try c.encode(true, forKey: .listItem) }
    }
}
