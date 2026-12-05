import Foundation
import HunchCore

/// How an app or site got into Settings → Apps (`KnownPlacesStore`).
public enum PlaceOrigin: Sendable, Equatable {
    /// Not listed yet (Hunch lists it the first time the user types there).
    case unlisted
    /// Listed by Hunch when the user typed there.
    case automatic
    /// Added with "+", listed because it has saved settings, or listed before apps added by Hunch
    /// started off (existing users keep what they had).
    case manual
    /// Removed with "−": not listed, and not added again automatically.
    case removed
}

/// Apps Hunch adds by itself under No category start with everything off (the user's rule,
/// 2026-11-28): Hunch knows nothing about them, so nothing happens there until the user drags the app
/// into a category or switches a feature on for it. Apps with a known ID (a built-in category, a
/// built-in per-app rule, a browser) and apps the user added or put under No category themselves
/// follow the general settings as before. Sites never start off: one under No category follows its
/// browser. With "Add apps automatically" on (Settings → General, the default since 2026-12-02), apps
/// Hunch lists from then on follow the general settings too and show the new-app chip (`NewAppChip`);
/// the places store reports them as `.manual`.
public enum UncategorizedApps {
    /// The layer between an app's built-in rule and its own choices for an app that starts off.
    public static let off: AppPolicyPatch = {
        var p = AppPolicyPatch()
        p.enabled = false
        p.autocorrectEnabled = false
        p.suggestedRepliesAllowed = false
        p.emoticonEmojiEnabled = false
        p.emojiSearchEnabled = false
        p.smartQuotesEnabled = false
        p.appliesTextReplacements = false
        // Ask a model used to follow the app's suggestions switch; it stays off here by default.
        p.macroKinds = [MacroKind.ask.rawValue: false]
        return p
    }()

    /// Hunch knows this app: a built-in category, a built-in per-app rule, or a browser.
    public static func isKnown(_ bundleID: String, automatic: AutoCategories = .builtIn,
                               seeds: [PolicyKey: AppPolicyPatch] = Seeds.table) -> Bool {
        automatic.apps[bundleID] != nil || seeds[.app(bundleID: bundleID)] != nil || Seeds.browsers.contains(bundleID)
    }

    /// Whether an app starts with everything off: unknown, in no category (neither its own nor an
    /// automatic one, and not an explicit None the user picked), and not added by the user.
    public static func startsOff(_ bundleID: String, origin: PlaceOrigin, categories: AppCategories,
                                 seeds: [PolicyKey: AppPolicyPatch] = Seeds.table) -> Bool {
        guard origin != .manual else { return false }
        if categories.isExplicit(.app(bundleID: bundleID)) { return false }
        if categories.category(ofApp: bundleID) != nil { return false }
        return !isKnown(bundleID, automatic: categories.automatic, seeds: seeds)
    }
}
