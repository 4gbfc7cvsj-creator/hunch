import Foundation

/// Google Docs, Sheets, Slides, Forms and Drawings all live on docs.google.com, so per-site
/// settings, the Apps & Sites list and the outcome logs can't tell them apart (crunch job 74).
/// With this on, each gets the short host Google itself redirects from (sheets.google.com,
/// slides.google.com, …), picked from the page's path; Docs stays docs.google.com. Off by default
/// (a product change for the user to decide); on with `defaults write <bundle id>
/// HunchGoogleAppSites -bool YES` or `HUNCH_GOOGLE_APP_SITES=1`.
public enum GoogleAppSites {
    public static let enabled: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_GOOGLE_APP_SITES"] { return env == "1" }
        return UserDefaults.standard.bool(forKey: "HunchGoogleAppSites")
    }()

    public static let docsHost = "docs.google.com"

    /// The first path part that names the app, and the site it gets.
    static let apps: [String: String] = [
        "document": "docs.google.com",
        "spreadsheets": "sheets.google.com",
        "presentation": "slides.google.com",
        "forms": "forms.google.com",
        "drawings": "drawings.google.com",
    ]

    /// The site for a page: `host` itself, except docs.google.com, which becomes the app's own site
    /// from the path (`/spreadsheets/d/…`, `/a/example.com/presentation/…`, `/spreadsheets/u/1/…`).
    /// A docs.google.com path that names no app (the home page) stays docs.google.com.
    public static func site(host: String, path: String) -> String {
        guard host == docsHost else { return host }
        // Workspace accounts can put "/a/<domain>" first; account switches "/u/<n>" anywhere.
        let parts = path.split(separator: "/").map { $0.lowercased() }
        let skipped = parts.first == "a" ? Array(parts.dropFirst(2)) : parts
        for part in skipped.prefix(3) {
            if let site = apps[part] { return site }
        }
        return host
    }
}
