import Foundation

/// The one-time hint for Google Docs with braille support off (crunch job 70): Docs then shares
/// none of a document's text, so Hunch can't suggest there. Off by default until the user has
/// looked at the copy; on with `defaults write <bundle id> HunchDocsBrailleHint -bool YES` or
/// `HUNCH_DOCS_BRAILLE_HINT=1`.
public enum DocsBrailleHint {
    public static let enabled: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_DOCS_BRAILLE_HINT"] { return env == "1" }
        return UserDefaults.standard.bool(forKey: "HunchDocsBrailleHint")
    }()

    /// Set once the hint was answered (either button): it never shows again.
    public static let dismissedKey = "HunchDocsBrailleHintDismissed"

    public static let title = "Turn on braille support in Google Docs"
    public static let body = "Docs keeps a document\u{2019}s text from other apps until its braille support is on, "
        + "so Hunch can\u{2019}t suggest here yet. In Docs, open Tools \u{2192} Accessibility and tick "
        + "Turn on screen reader support, then Turn on braille support."
    public static let tip = "Tip: turn off Docs\u{2019} own Smart Compose (Tools \u{2192} Preferences) so its "
        + "suggestions and Hunch\u{2019}s don\u{2019}t overlap."
    public static let openButton = "Open Docs\u{2019} Settings"
    public static let dismissButton = "Not Now"

    /// For Settings → Apps & Sites → docs.google.com, under Suggestions (a fact, not a tip).
    public static let settingsFooter = "Google Docs shares a document\u{2019}s text only with its braille support on: "
        + "in Docs, Tools \u{2192} Accessibility, tick screen reader support and braille support."

    /// What "Open Docs' Settings" types into Docs: its menu search (Option-/) for the Accessibility
    /// settings dialog, then Return. The dialog shows both boxes; nothing is toggled blind (Docs'
    /// own shortcuts for the two settings are toggles, and the screen reader state can't be read).
    public static let menuSearchText = "accessibility"

    /// Whether "Open Docs' Settings" may post its next key: only while Docs is still the front app, its hidden
    /// box still has focus, and nothing holds secure input. The keys are posted system-wide, so without this a
    /// card left on screen (or a switch during the steps) would type into another app, even a password field.
    public static func maySend(frontPID: Int32?, docsPID: Int32, stillDocsBox: Bool, secureInput: Bool) -> Bool {
        !secureInput && stillDocsBox && frontPID == docsPID
    }

    /// Slides and Drawings use the same hidden box as Docs, but the card's steps (Tools → Accessibility) are Docs'.
    /// Without a title the window is taken as Docs.
    public static func isDocsDocument(windowTitle: String?) -> Bool {
        guard let t = windowTitle else { return true }
        return !t.hasSuffix("Google Slides") && !t.hasSuffix("Google Drawings")
    }

    /// Whether to show the hint now.
    public static func shouldShow(enabled: Bool, dismissed: Bool, brailleOff: Bool, alreadyShowing: Bool) -> Bool {
        enabled && !dismissed && brailleOff && !alreadyShowing
    }
}
