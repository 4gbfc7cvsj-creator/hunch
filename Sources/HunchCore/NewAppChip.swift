import CoreGraphics
import Foundation

/// The new-app chip: the first time Hunch suggests or fixes something in an app it listed by itself
/// (with "Add apps automatically" on), a small card at the corner of the text field offers switches
/// for Suggestions and Autocorrect there, and a way to its page in Settings → Apps. In a browser the
/// chip is the browser's, on whatever site: its switches set the browser, which sites follow. Sites
/// get no chip of their own (one per new site was too much).
///
/// It stays while the user types there; switching away only hides it. It is answered for good (never
/// shown there again) by ×, a switch, the settings button, or a quiet yes: `quietYesCount` accepted
/// suggestions, or that many separate fixes left standing.
public enum NewAppChip {
    /// Accepted suggestions, or separate fixes left standing, that count as keeping things on.
    public static let quietYesCount = 3

    /// Where the chip stands for one app until it is answered.
    public struct Progress: Codable, Sendable, Equatable {
        /// Suggestions accepted there.
        public var accepted: Int = 0
        /// Separate fix moments left standing there: each change Hunch made counts once, however many
        /// words it touched; a change undone or put back takes its count away again.
        public var keptFixes: Int = 0

        public init(accepted: Int = 0, keptFixes: Int = 0) {
            self.accepted = accepted
            self.keptFixes = keptFixes
        }

        /// Enough use to count as a yes.
        public var isQuietYes: Bool { accepted >= NewAppChip.quietYesCount || keptFixes >= NewAppChip.quietYesCount }

        /// A fix moment made (+1) or taken back (−1); never below zero.
        public func notingFix(_ delta: Int) -> Progress {
            var p = self
            p.keptFixes = max(0, keptFixes + delta)
            return p
        }

        public func notingAccepted() -> Progress {
            var p = self
            p.accepted += 1
            return p
        }
    }

    /// The place the chip is about: always the app (a browser's chip is the browser's, whatever site).
    public static func target(bundleID: String) -> PolicyKey { .app(bundleID: bundleID) }

    /// Whether a newly listed place gets a pending chip: apps only.
    public static func offered(for key: PolicyKey) -> Bool {
        if case .app = key { true } else { false }
    }

    /// Whether to show the chip now.
    ///   - pending: the place has a chip not answered yet.
    ///   - suggestionsShown / autocorrectShown: the switches the chip would show (features on in
    ///     general); with neither, there is nothing to offer.
    ///   - otherCardShowing: another Hunch card (the Docs braille hint) is up.
    public static func shouldShow(enabled: Bool, pending: Bool, suggestionsShown: Bool, autocorrectShown: Bool,
                                  otherCardShowing: Bool) -> Bool {
        enabled && pending && (suggestionsShown || autocorrectShown) && !otherCardShowing
    }

    // MARK: Placement

    /// Gap between the chip and the field.
    public static let gap: CGFloat = 6

    /// The chip's frame (AppKit global coordinates, y up): just above the field's top-left corner,
    /// where the eye is when typing starts; else just below its bottom-left, else inside its top-left;
    /// without a usable field frame, inside the window's top-left under the title bar. Always kept
    /// within `visible` (the screen's visible frame).
    public static func frame(size: CGSize, field: CGRect?, window: CGRect?, visible: CGRect) -> CGRect {
        func clamped(_ r: CGRect) -> CGRect {
            var o = r.origin
            o.x = min(max(o.x, visible.minX), visible.maxX - size.width)
            o.y = min(max(o.y, visible.minY), visible.maxY - size.height)
            return CGRect(origin: o, size: size).integral
        }
        if let field, field.width > 0, field.height > 0, field.intersects(visible) {
            let left = max(field.minX, visible.minX)
            let above = CGRect(x: left, y: field.maxY + gap, width: size.width, height: size.height)
            if visible.contains(above) { return clamped(above) }
            let below = CGRect(x: left, y: field.minY - gap - size.height, width: size.width, height: size.height)
            if visible.contains(below) { return clamped(below) }
            let inside = CGRect(x: left + gap, y: min(field.maxY, visible.maxY) - gap - size.height,
                                width: size.width, height: size.height)
            return clamped(inside)
        }
        if let window {
            return clamped(CGRect(x: window.minX + 16, y: window.maxY - 60 - size.height,
                                  width: size.width, height: size.height))
        }
        return clamped(CGRect(x: visible.minX + 16, y: visible.maxY - 16 - size.height,
                              width: size.width, height: size.height))
    }

    // MARK: Copy

    /// "Hunch is on for Notes" / "Hunch is on for Safari".
    public static func title(placeName: String) -> String { "Hunch is on for \(placeName)" }
    public static let suggestionsLabel = "Suggestions"
    public static let autocorrectLabel = "Autocorrect"
    public static func settingsHelp(placeName: String) -> String {
        "Open \(placeName) in Settings \u{2192} Apps & Sites"
    }
    public static let closeHelp = "Keep these settings"
}
