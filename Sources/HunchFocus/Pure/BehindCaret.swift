import CoreGraphics
import Foundation

/// Pure math for autocorrect catch-up: a word that ends some way before a collapsed caret.
public enum BehindCaret {
    /// The range of the word: it starts `span` UTF-16 units before the caret and is `word` long.
    /// Nil when it would start before the field or reach past the caret.
    public static func wordRange(caret: Int, span: Int, word: Int) -> (location: Int, length: Int)? {
        guard caret >= 0, span >= word, word > 0, caret - span >= 0 else { return nil }
        return (caret - span, word)
    }

    /// Where the caret goes back to once the word changed length.
    public static func restoredCaret(caret: Int, word: Int, replacement: Int) -> Int {
        caret - word + replacement
    }

    /// A word's bounds worth highlighting: a real box no taller than a few lines (hosts that answer
    /// with the whole line or field box, or nothing, get no highlight).
    /// Why a word's bounds behind the caret weren't available (logged to find hosts without them).
    public enum BoundsMiss: String, Error, Sendable, Equatable {
        case focusMoved, noCaret, notCollapsed, noBounds, unusable, timedOut
        /// The text before the caret no longer ends with the expected text (changed since the read).
        case moved
    }

    /// A box that could be one word of `characters` characters on one line: not much wider than the
    /// word could be at its height (a host answering with the whole line or field is rejected).
    public static func fitsWord(_ rect: CGRect, characters: Int) -> Bool {
        rect.width <= max(24, CGFloat(max(1, characters)) * rect.height * 1.2) && rect.height <= 80
    }

    /// Most of `textToCaret` checked against the host (its end), and most typed after the read it
    /// came from that is still found: a bounds lookup reads `checkedTail + typedSlack` units.
    public static let checkedTail = 64
    public static let typedSlack = 24

    /// How many UTF-16 units were typed after `textToCaret` since the read it came from, given
    /// `window`, the host's text right before the caret now (`checkedTail + typedSlack` units or
    /// fewer at the field's start). 0 when nothing more was typed; nil when the window no longer
    /// holds the text (changed, or more typed than the slack). The occurrence nearest the caret wins.
    /// The lookups run a little after the read (typing bursts settle first): measuring from the
    /// caret without this put the line a key or two too far right while the user typed on, and
    /// the hosts that check the text (Chromium) dropped it, so the lines jumped or blinked.
    public static func typedSince(window: String, textToCaret: String) -> Int? {
        let needle = checkedText(textToCaret)
        guard !needle.isEmpty else { return 0 }
        if window.hasSuffix(needle) { return 0 }
        guard let r = window.range(of: needle, options: [.backwards, .literal]) else { return nil }
        let extra = window.utf16.distance(from: r.upperBound.samePosition(in: window.utf16) ?? window.utf16.endIndex,
                                          to: window.utf16.endIndex)
        return extra <= typedSlack ? extra : nil
    }

    /// The end of `textToCaret` that is checked (at most `checkedTail` characters).
    static func checkedText(_ textToCaret: String) -> String { String(textToCaret.suffix(checkedTail)) }

    /// UTF-16 units to read before the caret for `typedSince` (before clipping at the field's start).
    public static func windowLength(textToCaret: String) -> Int {
        checkedText(textToCaret).utf16.count + typedSlack
    }

    /// Which of `leaves` (the texts of the pieces a host shows `text` in, in order) holds the whole
    /// `range` (UTF-16) of `text`, and where in it. What `text` has between pieces (line breaks) is
    /// skipped. Nil when the pieces don't add up to `text`, or the range spans two.
    public static func leaf(_ leaves: [String], in text: String, holding range: Range<Int>) -> (index: Int, location: Int)? {
        let units = Array(text.utf16)
        func plain(_ u: UInt16) -> UInt16 { u == 0xA0 ? 0x20 : u }
        guard range.lowerBound >= 0, range.upperBound <= units.count, !range.isEmpty else { return nil }
        var at = 0
        for (i, leaf) in leaves.enumerated() {
            let piece = leaf.utf16.map(plain)
            guard !piece.isEmpty else { continue }
            func matches(_ start: Int) -> Bool {
                start + piece.count <= units.count && piece.indices.allSatisfy { plain(units[start + $0]) == piece[$0] }
            }
            while !matches(at) {
                // Only line breaks and what stands for an object may lie between two pieces.
                guard at < units.count, [0x0A, 0x0D, 0x2028, 0x2029, 0xFFFC, 0x200B].contains(units[at]) else { return nil }
                at += 1
            }
            if range.lowerBound < at { return nil }
            if range.upperBound <= at + piece.count { return (i, range.lowerBound - at) }
            at += piece.count
        }
        return nil
    }

    public static func usableWordRect(_ rect: CGRect?, maxHeight: CGFloat = 120) -> CGRect? {
        guard let rect, rect.width > 0.5, rect.height > 2, rect.height <= maxHeight, rect.width <= 1200,
              rect.minX.isFinite, rect.minY.isFinite else { return nil }
        return rect
    }
}
