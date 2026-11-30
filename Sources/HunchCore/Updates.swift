import Foundation

// MARK: Updates (pure)
//
// Hunch's releases are GitHub releases tagged `v<version>` with a `Hunch-<version>.dmg` asset. The app asks
// GitHub's "latest release" endpoint, compares the tag with its own `CFBundleShortVersionString`, and offers
// the DMG. Everything here is pure: parsing, comparing, and when an automatic check is due.

/// A dotted version like "1.0.2" (a leading "v" is dropped). Missing parts count as 0, so "1.1" == "1.1.0".
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    public init?(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("v") || t.hasPrefix("V") { t.removeFirst() }
        // A release tag with its build date ("v1.0.3-2026-11-29", as older release scripts made them).
        if let r = t.range(of: #"-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) { t.removeSubrange(r) }
        // Pre-release or build suffixes ("1.0.3-beta", "1.0.3+5") are not offered: refuse them.
        guard !t.isEmpty, t.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        let pieces = t.split(separator: ".", omittingEmptySubsequences: false)
        var parts: [Int] = []
        for piece in pieces {
            guard let n = Int(piece), n >= 0 else { return nil }
            parts.append(n)
        }
        self.parts = parts
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.parts.count, b.parts.count)
        for i in 0..<n {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
}

/// One release as GitHub describes it, reduced to what the updater needs.
public struct ReleaseInfo: Equatable, Sendable {
    public var version: AppVersion
    public var tag: String
    public var title: String
    /// The release's "What's new" part (the notes up to the next heading), or the whole notes if they have none.
    public var whatsNew: String
    /// The `.dmg` asset to download.
    public var dmgURL: URL
    /// The release page, for "View on GitHub".
    public var pageURL: URL?

    public static func == (a: ReleaseInfo, b: ReleaseInfo) -> Bool {
        a.version == b.version && a.tag == b.tag && a.dmgURL == b.dmgURL
    }

    public enum ParseError: Error, Equatable {
        case notJSON
        case draftOrPrerelease
        case badTag(String)
        case noDMG
    }

    /// Parses GitHub's `GET /repos/{owner}/{repo}/releases/latest` response.
    public static func parse(gitHubJSON data: Data) throws -> ReleaseInfo {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
        struct Release: Decodable {
            let tag_name: String
            let name: String?
            let body: String?
            let html_url: String?
            let draft: Bool?
            let prerelease: Bool?
            let assets: [Asset]?
        }
        let release: Release
        do { release = try JSONDecoder().decode(Release.self, from: data) } catch { throw ParseError.notJSON }
        if release.draft == true || release.prerelease == true { throw ParseError.draftOrPrerelease }
        guard let version = AppVersion(release.tag_name) else { throw ParseError.badTag(release.tag_name) }
        let dmgs = (release.assets ?? []).filter { $0.name.lowercased().hasSuffix(".dmg") }
        // Prefer the one named for the app; else the only DMG.
        let pick = dmgs.first { $0.name.hasPrefix("Hunch") } ?? (dmgs.count == 1 ? dmgs.first : nil)
        guard let asset = pick, let url = URL(string: asset.browser_download_url) else { throw ParseError.noDMG }
        return ReleaseInfo(
            version: version, tag: release.tag_name,
            title: release.name?.isEmpty == false ? release.name! : "Hunch \(version)",
            whatsNew: whatsNewSection(release.body ?? ""),
            dmgURL: url, pageURL: release.html_url.flatMap(URL.init(string:)))
    }

    /// The text under a "What's new" heading, up to the next heading of the same or a higher level. Notes
    /// without such a heading come back whole (trimmed).
    public static func whatsNewSection(_ notes: String) -> String {
        let lines = notes.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        func level(_ line: String) -> Int? {
            let hashes = line.prefix { $0 == "#" }.count
            return hashes > 0 && line.dropFirst(hashes).hasPrefix(" ") ? hashes : nil
        }
        guard let start = lines.firstIndex(where: {
            level($0) != nil
                && $0.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").contains("what's new")
        }), let startLevel = level(lines[start]) else {
            return notes.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var out: [String] = []
        for line in lines[(start + 1)...] {
            if let l = level(line), l <= startLevel { break }
            out.append(line)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: AppVersion)
    case available(ReleaseInfo)
}

public enum UpdatePolicy {
    /// Newer than the running version → offer it; same or older → up to date.
    public static func compare(current: AppVersion, latest: ReleaseInfo) -> UpdateCheckResult {
        latest.version > current ? .available(latest) : .upToDate(current: current)
    }

    /// About once a day.
    public static let automaticInterval: TimeInterval = 24 * 60 * 60

    /// An automatic check is due when none was made yet, a day has passed, or the clock went backwards.
    public static func isDue(lastCheck: Date?, now: Date, interval: TimeInterval = automaticInterval) -> Bool {
        guard let last = lastCheck else { return true }
        let elapsed = now.timeIntervalSince(last)
        return elapsed < 0 || elapsed >= interval
    }

    /// The bundle version found inside a downloaded DMG must be the one offered (or newer), never older or equal
    /// to what runs: a stale or swapped asset is refused.
    public static func acceptsDownloaded(bundleVersion: String?, offered: AppVersion, current: AppVersion) -> Bool {
        guard let text = bundleVersion, let found = AppVersion(text) else { return false }
        return found >= offered && found > current
    }
}
