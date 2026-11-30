import Foundation

/// How a listed website is named and drawn in Settings: its address trimmed for a small label, and
/// (when the user asks Hunch to fetch them) the icon and short name the site publishes about itself.
public enum SiteIdentity {
    /// The host to contact for a site pattern ("*.example.com" → "example.com"); nil when it isn't a host.
    public static func host(ofPattern pattern: String) -> String? {
        var host = pattern.lowercased()
        if host.hasPrefix("*.") { host.removeFirst(2) }
        return isPlainHost(host) ? host : nil
    }

    /// A bare host name: dot-separated labels of letters, digits and "-", at least two labels. Anything
    /// that would make "https://<host>/" reach another host ("a.com@b.com", "a.com#x", "a.com:81") or
    /// name a file badly is refused.
    public static func isPlainHost(_ host: String) -> Bool {
        guard host.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }

    /// Whether Fetch Website Icons may contact `host`: not this Mac, the local network or a private address
    /// (sites listed from an intranet page are skipped).
    public static func isPublicHost(_ host: String) -> Bool {
        let h = host.lowercased()
        let localSuffixes = [".local", ".localhost", ".internal", ".lan", ".home", ".home.arpa", ".intranet", ".corp"]
        if h == "localhost" || localSuffixes.contains(where: { h.hasSuffix($0) }) { return false }
        let parts = h.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4, h.split(separator: ".").count == 4 else { return true }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (0, _), (169, 254), (192, 168): return false
        case (172, 16...31), (100, 64...127): return false
        default: return true
        }
    }

    /// The address as a label: without "*." and "www.", with a break opportunity after every dot so a
    /// long address wraps between its parts ("docs.google." / "com") instead of mid-word.
    public static func label(forPattern pattern: String) -> String {
        var name = pattern
        if name.hasPrefix("*.") { name.removeFirst(2) }
        if name.lowercased().hasPrefix("www."), name.split(separator: ".").count > 2 { name.removeFirst(4) }
        return name.replacingOccurrences(of: ".", with: ".\u{200B}")
    }

    /// An icon the page or its manifest points at.
    public struct IconCandidate: Equatable, Sendable {
        public var url: URL
        /// The largest side in pixels, when the page says.
        public var size: Int?
        public init(url: URL, size: Int?) {
            self.url = url
            self.size = size
        }
    }

    /// What a site's front page says about itself.
    public struct Page: Equatable, Sendable {
        public var manifest: URL?
        public var icons: [IconCandidate] = []
        /// From `apple-mobile-web-app-title`, `application-name` or `og:site_name`, in that order.
        public var shortName: String?
    }

    /// Reads the `<link>` and `<meta>` tags in the page's head.
    public static func parsePage(_ html: String, base: URL) -> Page {
        let head = html.range(of: "</head>", options: .caseInsensitive).map { String(html[..<$0.lowerBound]) } ?? html
        var page = Page()
        var names: [String: String] = [:]
        for tag in tags(named: "link", in: head) {
            guard let rel = tag["rel"]?.lowercased(), let href = tag["href"],
                  let url = URL(string: decodeEntities(href), relativeTo: base)?.absoluteURL else { continue }
            let rels = Set(rel.split(separator: " ").map(String.init))
            if rels.contains("manifest") {
                page.manifest = page.manifest ?? url
            } else if rels.contains("apple-touch-icon") || rels.contains("apple-touch-icon-precomposed") {
                page.icons.append(IconCandidate(url: url, size: largestSide(tag["sizes"]) ?? 180))
            } else if rels.contains("icon") {
                if tag["type"]?.lowercased() == "image/svg+xml" || url.pathExtension.lowercased() == "svg" { continue }
                page.icons.append(IconCandidate(url: url, size: largestSide(tag["sizes"])))
            }
        }
        for tag in tags(named: "meta", in: head) {
            guard let key = (tag["name"] ?? tag["property"])?.lowercased(), let content = tag["content"] else { continue }
            if names[key] == nil { names[key] = decodeEntities(content) }
        }
        page.shortName = ["apple-mobile-web-app-title", "application-name", "og:site_name"]
            .lazy.compactMap { names[$0].flatMap(cleanName) }.first
        return page
    }

    /// A web app manifest's short name (else its name, when short) and icons.
    public static func parseManifest(_ data: Data, base: URL) -> (shortName: String?, icons: [IconCandidate]) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, []) }
        let name = (json["short_name"] as? String).flatMap(cleanName) ?? (json["name"] as? String).flatMap(cleanName)
        let icons = (json["icons"] as? [[String: Any]] ?? []).compactMap { icon -> IconCandidate? in
            guard let src = icon["src"] as? String, let url = URL(string: src, relativeTo: base)?.absoluteURL,
                  (icon["type"] as? String)?.lowercased() != "image/svg+xml", url.pathExtension.lowercased() != "svg"
            else { return nil }
            return IconCandidate(url: url, size: largestSide(icon["sizes"] as? String))
        }
        return (name, icons)
    }

    /// The icons to try, best first: the smallest at least 96 px, then larger ones, then smaller ones by
    /// size, then those of unknown size, and last the site's `/favicon.ico`.
    public static func iconsToTry(_ candidates: [IconCandidate], host: String) -> [URL] {
        func rank(_ c: IconCandidate) -> (Int, Int) {
            guard let s = c.size else { return (2, 0) }
            return s >= 96 ? (0, s) : (1, -s)
        }
        var seen = Set<URL>()
        var urls = candidates.sorted { rank($0) < rank($1) }.map(\.url).filter { seen.insert($0).inserted }
        if let ico = URL(string: "https://\(host)/favicon.ico"), !seen.contains(ico) { urls.append(ico) }
        return urls
    }

    /// A name short enough to sit under an icon; nil when empty or too long (a page title, a slogan).
    public static func cleanName(_ raw: String) -> String? {
        let name = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 20 else { return nil }
        return name
    }

    // MARK: Parsing helpers

    /// Each `<name …>` tag's attributes (lowercased keys).
    static func tags(named name: String, in html: String) -> [[String: String]] {
        guard let tagRegex = try? NSRegularExpression(pattern: "<\(name)\\b([^>]*)>", options: [.caseInsensitive]),
              let attrRegex = try? NSRegularExpression(
                pattern: #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#) else { return [] }
        let ns = html as NSString
        return tagRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)).map { match in
            let body = ns.substring(with: match.range(at: 1))
            let bns = body as NSString
            var attrs: [String: String] = [:]
            for a in attrRegex.matches(in: body, range: NSRange(location: 0, length: bns.length)) {
                let key = bns.substring(with: a.range(at: 1)).lowercased()
                let value = (2...4).lazy.map { a.range(at: $0) }.first { $0.location != NSNotFound }
                    .map { bns.substring(with: $0) } ?? ""
                if attrs[key] == nil { attrs[key] = value }
            }
            return attrs
        }
    }

    /// "16x16 32x32" → 32; "any" → nil.
    static func largestSide(_ sizes: String?) -> Int? {
        sizes?.lowercased().split(separator: " ").compactMap { part -> Int? in
            let sides = part.split(separator: "x").compactMap { Int($0) }
            return sides.count == 2 ? max(sides[0], sides[1]) : nil
        }.max()
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = s
        for (entity, char) in [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&apos;", "'"),
                               ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")] {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        return out
    }
}
