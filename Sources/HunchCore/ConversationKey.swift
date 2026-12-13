// Which conversation a field belongs to: the app or site plus the window title (a chat's name, an email's
// subject). Thread tones are kept per conversation in memory; a picked suggestion style sticks to the
// conversation on disk, only while window titles are allowed as context, and only as a hash, so no
// window title is ever saved (crunch job 77).
import Foundation

public enum ConversationKey {
    /// "host-or-bundle|title", nil without a window title or with a generic one (no conversation key, no
    /// memory: the caller keeps it per field).
    public static func make(bundleID: String, urlHost: String?, windowTitle: String?, appName: String? = nil) -> String? {
        let title = cleanTitle(windowTitle ?? "")
        guard !title.isEmpty, !isGeneric(title, appName: appName) else { return nil }
        return "\(urlHost ?? bundleID)|\(title)"
    }

    /// A title many unrelated windows share: every Mail "New Message", every "Untitled" document, a mailbox
    /// ("Inbox (3) - … - Gmail"), a new tab, or just the app's name. Keying on it would carry one window's
    /// tone and picked style into the next (code-review-3 P1-1).
    public static func isGeneric(_ title: String, appName: String?) -> Bool {
        let t = title.lowercased()
        if let appName, !appName.isEmpty, t == appName.lowercased() { return true }
        return t.range(of: genericPattern, options: .regularExpression) != nil
    }

    /// The title with what changes within one conversation taken off the front: unread counts ("(3) ")
    /// and reply/forward prefixes ("Re: Fwd: RE: "), so a mail thread or a browser chat with new messages
    /// keeps one key.
    public static func cleanTitle(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        while let r = t.range(of: prefixPattern, options: [.regularExpression, .caseInsensitive]) {
            t = String(t[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t
    }

    static let prefixPattern = #"^(\(\d+\+?\)|(re|fwd?|aw|wg|sv)(\[\d+\])?\s*:)\s*"#

    static let genericPattern = #"^(untitled|new message|inbox|new tab|new document)(\b[^a-z].*)?$"#

    /// A stable 64-bit FNV-1a hash of a key, hex: what the style memory saves instead of the title.
    public static func hashed(_ key: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}

/// Suggestion styles picked per conversation, saved locally as hashed keys (oldest dropped past `limit`).
/// The app uses it only while window titles are allowed as context (`windowTitleContextEnabled`).
public struct StickyStyles: Codable, Sendable, Equatable {
    /// Hashed conversation key → picked style id, in the order picked (newest last).
    public private(set) var entries: [Entry] = []
    public static let limit = 500

    public struct Entry: Codable, Sendable, Equatable {
        public var key: String
        public var styleID: String
    }

    public init() {}

    public func style(for conversation: String) -> String? {
        let key = ConversationKey.hashed(conversation)
        return entries.last { $0.key == key }?.styleID
    }

    /// Remembers `styleID` for the conversation; nil forgets it (back on the automatic tone).
    public mutating func set(_ styleID: String?, for conversation: String) {
        let key = ConversationKey.hashed(conversation)
        entries.removeAll { $0.key == key }
        if let styleID { entries.append(Entry(key: key, styleID: styleID)) }
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
    }

    public mutating func removeAll() { entries.removeAll() }

    // MARK: File

    public static func load(from url: URL) -> StickyStyles {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(StickyStyles.self, from: data) else { return StickyStyles() }
        return decoded
    }

    public func save(to url: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
