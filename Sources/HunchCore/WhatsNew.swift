import Foundation

/// The "What's new" sheet shown the first time Settings opens after an update.
///
/// The notes ship inside the app (not fetched), so they work offline and always match the installed
/// build. Each push adds the new version's entry at the top of `entries`, with the same bullets as the
/// README's Updates section and the wiki's Updates page.
public enum WhatsNew {
    public struct Entry: Equatable, Sendable {
        public let version: String
        /// Release date, "yyyy-MM-dd".
        public let date: String
        /// User-facing bullets; `**bold**` Markdown allowed.
        public let bullets: [String]

        public init(version: String, date: String, bullets: [String]) {
            self.version = version
            self.date = date
            self.bullets = bullets
        }
    }

    /// UserDefaults key: the newest version whose notes were seen (or skipped on purpose).
    public static let seenKey = "whatsNewSeenVersion"

    /// Older versions' notes.
    public static let updatesPage = URL(string: "https://github.com/4gbfc7cvsj-creator/hunch/wiki/Updates")!

    /// Newest first.
    public static let entries: [Entry] = [
        Entry(version: "1.0.6", date: "2026-12-05", bullets: [
            "**Macros** (Settings → Macros): type a trigger and a macro in any text box, and Tab puts the result in. Math (/5*12, /200+10%), units (/10km to mi), dates (/tmrw, /today mmdd), your own snippets (/sig, with {date}, {clipboard} and {cursor}), model commands that rework the text before them (/fix), and Ask a model (/claude what's…). Each kind has its own switch and trigger, in general or per app, site and category, and macros work with Suggestions off.",
            "Direct Prompts are now **Ask a model**: type the trigger and the model's name. Models saved without a prefix stay off until you turn them on.",
            "Model commands can also **read the screen** (off by default); the Privacy pane says when that text goes online.",
            "A **pick list** under the caret for emoji (:) and macro names (/): arrow keys pick, Tab puts it in, Escape closes. Apps with their own list keep theirs.",
            "Settings: a regrouped sidebar, with About in a footer.",
            "Long suggestions mostly end at 8–9 words, unless Hunch is very sure, and the blurred placeholder waits for the fourth word on a line when Start suggesting after is Auto.",
        ]),
        Entry(version: "1.0.5", date: "2026-12-04", bullets: [
            "**Tone from where you write**: Hunch reads on your Mac whether a conversation is casual or formal and matches it. Styles are now Auto, Casual and Formal (length is dynamic length's job, so Concise and Detailed are gone).",
            "**Write for me** answers the other side's newest message in chats and email drafts, and shows a note instead of a draft that only copies the screen.",
            "**Online models**: add an online provider with its address and key, and send a prompt to any model by typing its prefix and pressing Tab (Direct Prompts). A new **Local only** switch per app, site and category keeps that place's text on this Mac, and the Privacy pane lists what goes online.",
            "**Google Docs in Chrome** gets inline suggestions (turn on Docs' braille support); Gmail's Smart Compose stays out of the way, and Sheets stays quiet while you type a formula.",
            "New apps start with Hunch on, with a one-time chip to turn things off (one per browser, not per site).",
            "Strong autocorrect keeps fixing while a misspelled word is left, shows it as one correction, and never adds brackets or quotes.",
            "**Fix quotes** (Autocorrect → Customizations, off by default): text inside quotation marks stays exactly as you typed it. Turn it on, in general or per app, site and category, to correct quoted words too.",
            "Settings: tidier Suggestions and Dictation panes, collapsible Apps & Sites, and a **What's new** sheet the first time Settings opens after an update.",
            "Fixes: quick replies no longer offer a copied sender header, avatar initials or timestamp; floating cards hide when you leave the text box; Strong's corrections are dropped less often in slower apps, and Strong no longer rereads a word you put back.",
        ]),
        Entry(version: "1.0.4", date: "2026-11-30", bullets: [
            "\"Start suggesting after\" has a new **Auto** setting, the default for new installs: past the first word, Hunch's own confidence decides, and the first words of a line need a surer guess, so early suggestions show less often but are right more often.",
            "Quick replies first check whether anything on screen is actually waiting for a reply, and no longer offer back a copy of an earlier message.",
            "Quick replies read Chinese on screen (simplified and traditional), so they answer in the right language.",
            "Dynamic length suggests at least two words.",
            "Models: delete a model to the Trash with a swipe, right-click or the Delete key; the Dynamic Power pickers offer models you haven't downloaded yet.",
            "Fixes: a suggestion stops at the text box's edge when the caret sits on it; the Fade in and Materialize previews animate again; Apps & Sites tiles show one focus ring and the settings sheet grows with the window; Quick Start's Open at login switch lines up with the card.",
        ]),
    ]

    /// The entries to show now, newest first; empty means no sheet.
    /// - Parameters:
    ///   - running: the app's `CFBundleShortVersionString` ("dev" or anything unparsable never shows).
    ///   - seen: the stored `seenKey` value; nil when this app never recorded one (an install from before
    ///     this sheet existed: show only the running version's notes).
    ///   - onboarded: the welcome tour was finished. A fresh install hasn't, and the tour covers it.
    public static func toShow(running: String, seen: String?, onboarded: Bool,
                              entries: [Entry] = entries) -> [Entry] {
        guard onboarded, let now = AppVersion(running) else { return [] }
        guard let seenText = seen, let last = AppVersion(seenText) else {
            return entries.filter { AppVersion($0.version) == now }
        }
        return entries.filter { entry in
            guard let v = AppVersion(entry.version) else { return false }
            return last < v && !(now < v)
        }
    }

    /// Records the running version as seen (no-op for dev builds).
    public static func markSeen(running: String, in defaults: UserDefaults = .standard) {
        guard AppVersion(running) != nil else { return }
        defaults.set(running, forKey: seenKey)
    }

    /// The running app's version, or "dev" outside a bundle.
    public static var runningVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }
}
