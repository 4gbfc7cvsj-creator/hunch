import Foundation

/// The Screen card: in an app that reports no caret position (Hunch only estimates where the caret
/// is) and where screen context is off, a small card at the corner of the text field says Hunch needs
/// the screen to find where you're typing there, with a switch that sets the app's own screen
/// context to On (`AppPolicy.screenContextSetOnHere`, which works with Screen Awareness off) and ×.
/// In a browser the card is the site's: the browser's own On would turn screen context on for every
/// site, past the Browsers category that keeps unknown sites off.
///
/// Shown once per app or site: × or the switch answers it for good. Switching away only hides it; the
/// switch can be flipped back while it's up (back to what was saved before).
public enum ScreenCard {
    /// UserDefaults key: bundle IDs (and, in browsers, site hosts) whose card was answered.
    public static let answeredKey = "screenCardAnsweredApps"

    /// The place the card is about: the site in a browser, else the app.
    public static func target(bundleID: String, urlHost: String?) -> PolicyKey {
        site(urlHost).map { .domain(pattern: $0) } ?? .app(bundleID: bundleID)
    }

    /// What `answeredKey` remembers: the site's host in a browser, else the bundle ID.
    public static func answerID(bundleID: String, urlHost: String?) -> String { site(urlHost) ?? bundleID }

    /// The host a card is about ("www." dropped), nil when there is none.
    static func site(_ urlHost: String?) -> String? {
        var h = (urlHost ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h.isEmpty ? nil : h
    }

    /// Whether to show the card now.
    ///   - estimatedCaret: the host reports no caret position here, and Hunch would otherwise find it
    ///     on the screen (a caret line to place the suggestion on).
    ///   - screenOn: screen context in effect here (`AppPolicy.screenContextOn`).
    ///   - suggestionsOn: suggestions are on here (the card is about placing them).
    ///   - answered: the card was answered in this app or site before.
    ///   - otherCardShowing: another Hunch card is up (new-app chip, Docs hint).
    public static func shouldShow(estimatedCaret: Bool, screenOn: Bool, suggestionsOn: Bool, secure: Bool,
                                  answered: Bool, otherCardShowing: Bool) -> Bool {
        estimatedCaret && !screenOn && suggestionsOn && !secure && !answered && !otherCardShowing
    }

    /// "Screen context for Discord".
    public static func title(placeName: String) -> String { "Screen context for \(placeName)" }
    public static func body(placeName: String) -> String {
        "\(placeName) doesn't tell Hunch where you're typing. Turn on screen context so Hunch can find it "
            + "on the screen and put suggestions in the right place."
    }
    public static let switchLabel = "Screen context"
    public static let closeHelp = "Close (change it later in Settings → Apps & Sites)"
}
