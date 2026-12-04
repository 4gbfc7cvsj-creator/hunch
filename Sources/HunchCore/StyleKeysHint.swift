// The one-time hint about the style keys (crunch job 77). Never on a first suggestion: it shows once, on
// a suggestion in an app where the user already closed the new-app chip ("Hunch is working on …") and
// left suggestions on there, so they've settled in. Copy is a draft for the user.
import Foundation

public enum StyleKeysHint {
    /// Set once the hint has shown (it never shows again).
    public static let shownKey = "HunchStyleKeysHintShown"
    /// Apps (bundle ids) where the new-app chip was closed with suggestions left on.
    public static let eligibleAppsKey = "HunchStyleKeysHintApps"

    public static let title = "Not the tone you want?"
    public static func body(next: String?, previous: String?) -> String {
        let keys: String
        switch (next, previous) {
        case let (n?, p?): keys = "Press \(n) or \(p)"
        case let (n?, nil): keys = "Press \(n)"
        case let (nil, p?): keys = "Press \(p)"
        case (nil, nil): keys = "Set the style keys in Settings \u{2192} Shortcuts, then press them"
        }
        return "Hunch matches the tone of each conversation. \(keys) with a suggestion showing to try "
            + "Casual or Formal instead."
    }
    public static let dismissButton = "Got It"

    /// Whether to show the hint on the suggestion that just appeared.
    ///   - shown: it has shown before.
    ///   - eligibleApp: the new-app chip was closed in this app with suggestions left on.
    ///   - stylesUsable: at least one suggestion style is on.
    ///   - otherCardShowing: the new-app chip or another Hunch card is up.
    public static func shouldShow(shown: Bool, eligibleApp: Bool, stylesUsable: Bool, otherCardShowing: Bool) -> Bool {
        !shown && eligibleApp && stylesUsable && !otherCardShowing
    }
}
