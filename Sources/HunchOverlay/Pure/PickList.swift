import Foundation

/// One row of the pick list under the caret (`:` emoji search, `/` macro names).
public struct PickRow: Sendable, Equatable {
    /// An emoji drawn at the row's start, or nil (macros lead with their trigger and name).
    public var icon: String?
    /// `:fire:` or `/sig`.
    public var title: String
    /// The emoji's name, or what the macro does (snippet's first line, command label, Ask model).
    public var detail: String

    public init(icon: String? = nil, title: String, detail: String) {
        self.icon = icon
        self.title = title
        self.detail = detail
    }
}

/// When the pick list shows and how its highlight moves. Pure.
public enum PickListRules {
    /// A list needs two rows or more; one match stays a plain ghost.
    public static func showsList(rows: Int) -> Bool { rows > 1 }

    /// Up/Down: the next or previous row, wrapping around.
    public static func move(_ selected: Int, count: Int, forward: Bool) -> Int {
        guard count > 0 else { return 0 }
        return ((selected + (forward ? 1 : -1)) % count + count) % count
    }

    /// Apps and sites that show their own `:` or `/` list under the caret. Hunch's list steps aside
    /// there (the single ghost stays as before), or both would answer the arrows and Tab.
    /// Bundle IDs and hosts; a host matches itself and its subdomains.
    public static let ownListApps: Set<String> = [
        "com.anthropic.claudefordesktop",   // Claude Desktop (`:` emoji, `/` commands)
        "com.tinyspeck.slackmacgap",        // Slack
        "com.hnc.Discord",                  // Discord
        "com.microsoft.teams2", "com.microsoft.teams",
        "notion.id",                        // Notion
    ]
    public static let ownListHosts: [String] = [
        "claude.ai", "slack.com", "discord.com", "github.com", "notion.so", "linear.app",
        "teams.microsoft.com",
    ]

    public static func appShowsOwnList(bundleID: String, urlHost: String?) -> Bool {
        if ownListApps.contains(bundleID) { return true }
        guard let host = urlHost?.lowercased() else { return false }
        return ownListHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
