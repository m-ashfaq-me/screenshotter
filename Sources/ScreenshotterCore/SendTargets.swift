/// Which open apps to offer as places to paste a capture, and in what order.
public enum SendTargets {
    /// An app that is running and has a Dock icon.
    public struct RunningApp: Equatable {
        public let bundleID: String
        public let pid: Int32

        public init(bundleID: String, pid: Int32) {
            self.bundleID = bundleID
            self.pid = pid
        }
    }

    /// Apps known to take a pasted picture in the place the user types. The
    /// order is the fallback ranking for apps that have not been used since
    /// Screenshotter started. Browsers are left out: the app cannot tell which
    /// tab is showing.
    public static let knownBundleIDs: [String] = [
        "com.anthropic.claudefordesktop",
        "com.openai.chat",
        "com.tinyspeck.slackmacgap",
        "com.apple.MobileSMS",
        "com.apple.mail",
        "com.apple.Notes",
        "com.microsoft.teams2",
        "com.hnc.Discord",
        "net.whatsapp.WhatsApp",
        "ru.keepcoder.Telegram",
        "com.microsoft.Outlook",
        "notion.id",
        "md.obsidian",
        "net.shinyfrog.bear",
        "com.figma.Desktop",
        "com.apple.iWork.Pages",
        "com.microsoft.Word",
        "com.apple.TextEdit",
    ]

    /// The process IDs to offer, best first: known apps only, the most
    /// recently used ahead of the rest, one entry per app, at most `limit`.
    ///
    /// - Parameter recentPIDs: Apps the user has switched to, newest first.
    public static func rank(running: [RunningApp], recentPIDs: [Int32], limit: Int) -> [Int32] {
        guard limit > 0 else { return [] }
        var fallbackOrder: [String: Int] = [:]
        for (index, id) in knownBundleIDs.enumerated() { fallbackOrder[id] = index }
        var recency: [Int32: Int] = [:]
        for (index, pid) in recentPIDs.enumerated() where recency[pid] == nil { recency[pid] = index }

        let known = running.filter { fallbackOrder[$0.bundleID] != nil }
        let sorted = known.sorted { a, b in
            switch (recency[a.pid], recency[b.pid]) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return fallbackOrder[a.bundleID]! < fallbackOrder[b.bundleID]!
            }
        }

        var seen = Set<String>()
        var result: [Int32] = []
        for app in sorted where seen.insert(app.bundleID).inserted {
            result.append(app.pid)
            if result.count == limit { break }
        }
        return result
    }
}
