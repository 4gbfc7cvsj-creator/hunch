import CoreGraphics
import CoreText
import Foundation

/// Where a field's typed line sits, found on screen (`TypedTextLocator`) for fields that report no
/// text positions. Kept relative to the field frame, so it survives the window moving; the caret
/// for any later text on that line is the line start plus the text's width at the matched size.
public struct TypedTextAnchor: Sendable, Equatable, Codable {
    /// Pen x where the line starts, from the field's left edge (points).
    public var startOffset: CGFloat
    /// Baseline above the field's bottom edge (AppKit, points).
    public var baselineOffset: CGFloat
    /// Font size the typed text matched at.
    public var pointSize: CGFloat
    /// Rightmost caret x, from the field's right edge (negative = inside): past it the host scrolls
    /// or cuts the line. Kept from the right edge so one anchor fits the field at any width.
    /// Nil: the field's own right edge (less 2 pt).
    public var rightLimitMargin: CGFloat?
    public init(startOffset: CGFloat, baselineOffset: CGFloat, pointSize: CGFloat, rightLimitMargin: CGFloat? = nil) {
        self.startOffset = startOffset
        self.baselineOffset = baselineOffset
        self.pointSize = pointSize
        self.rightLimitMargin = rightLimitMargin
    }

    /// Finite numbers and a plausible size (a saved anchor from a damaged file is dropped).
    public var isValid: Bool {
        startOffset.isFinite && baselineOffset.isFinite && pointSize.isFinite && pointSize > 0
            && pointSize <= TemplateMatch.maximumPointSize
            && (rightLimitMargin?.isFinite ?? true)
    }

    /// Where to look for the caret (AppKit global), before clipping to the host's window: a
    /// quarter of the field's width to its left and a whole width to its right (Chrome reports its
    /// address bar ~330 pt left of where it is). Vertically the field's bottom `maximumBandHeight`
    /// (the caret's line ends a wrapped field, which grows upward), plus enough for a line taller
    /// than a short field reports (half its height), but only a few points past a tall padded box
    /// (the new Discord's 56 pt one): what lies past it (a reply bar, the Dock drawn over the
    /// window's bottom) outweighed a dark box's text and pulled matches off the line.
    public static func searchBand(fieldFrame field: CGRect) -> CGRect {
        let height = min(field.height, maximumBandHeight)
        let margin = max(4, min(height * 0.5, 28 - height * 0.5))
        return CGRect(x: field.minX - field.width * 0.25, y: field.minY - margin,
                      width: field.width * 2.25, height: height + margin * 2)
    }

    /// Tallest part of a field searched (its bottom): two or three lines.
    public static let maximumBandHeight: CGFloat = 72

    /// True when a look can find the caret after `before`: something to match on its last line.
    public static func isEligible(before: String) -> Bool {
        !InkCaret.tails(before: before).isEmpty && before.filter { !$0.isWhitespace }.count >= 4
    }

    /// True when a caret can be placed after `before` from a known anchor: one line, not empty.
    public static func isPlaceable(before: String) -> Bool {
        !before.isEmpty && !before.contains(where: \.isNewline)
    }

    /// Caret rect (AppKit global) after `text` drawn in `font` (at `pointSize`), or nil when the
    /// text is a different line or would run past the right limit (a host scrolls it then, and
    /// the line no longer starts where it was found).
    public func caret(after text: String, fieldFrame frame: CGRect, font: CTFont) -> CGRect? {
        guard frame.width > 0, frame.height > 0, !text.contains(where: \.isNewline) else { return nil }
        let x = frame.minX + startOffset + CGFloat(TemplateMatch.lineWidth(text, font: font))
        guard x <= frame.maxX + (rightLimitMargin ?? -2) else { return nil }
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let baseline = frame.minY + baselineOffset
        return CGRect(x: x, y: baseline - descent, width: 1, height: ascent + descent)
    }
}

/// One look's caret (`TypedTextLocator`), relative to the field so it survives the window moving.
public struct TypedCaretLook: Sendable, Equatable {
    /// Caret x from the field's left edge (points).
    public var caretOffset: CGFloat
    /// Baseline above the field's bottom edge (AppKit, points): the caret's line ends a field
    /// that grows upward, so this holds while the field's height does.
    public var baselineOffset: CGFloat
    public var pointSize: CGFloat
    /// Rightmost caret x from the field's right edge (`TypedTextAnchor.rightLimitMargin`).
    public var rightLimitMargin: CGFloat
    /// True when the host's own caret bar was seen.
    public var hostCaret: Bool
    /// Where the field's line starts, when the look matched all of its text (one line): kept per
    /// app and field height for a new message's first words (`TypedAnchorBook`).
    public var lineStart: TypedTextAnchor?

    public init(caretOffset: CGFloat, baselineOffset: CGFloat, pointSize: CGFloat, rightLimitMargin: CGFloat,
                hostCaret: Bool, lineStart: TypedTextAnchor?) {
        self.caretOffset = caretOffset
        self.baselineOffset = baselineOffset
        self.pointSize = pointSize
        self.rightLimitMargin = rightLimitMargin
        self.hostCaret = hostCaret
        self.lineStart = lineStart
    }
}

/// The caret between looks: the last look's caret moved by the width of what was typed (or
/// deleted) on its line since. A look every second and a half or so keeps that to a few letters,
/// so our face's width, a percent or two off the host's, never adds up to anything visible.
public struct TypedCaret: Sendable, Equatable {
    public var look: TypedCaretLook
    /// The text before the caret when the look was taken.
    public var text: String
    /// The field's height then: a field that grew or shrank has rewrapped its lines.
    public var fieldHeight: CGFloat

    public init(look: TypedCaretLook, text: String, fieldHeight: CGFloat) {
        self.look = look
        self.text = text
        self.fieldHeight = fieldHeight
    }

    /// Caret rect (AppKit global) for `before`, or nil when this look no longer places it: the
    /// field changed height, the text changed other than at its end, a line break was typed or
    /// deleted since, or the caret would run past the line's right limit (the host wraps there).
    public func caret(before: String, fieldFrame frame: CGRect, font: CTFont) -> CGRect? {
        guard frame.width > 0, frame.height > 0, abs(frame.height - fieldHeight) < 1 else { return nil }
        var dx: CGFloat
        if before.hasPrefix(text) {
            let added = before.dropFirst(text.count)
            guard !added.contains(where: \.isNewline) else { return nil }
            dx = CGFloat(TemplateMatch.lineWidth(String(added), font: font))
        } else if text.hasPrefix(before), !before.isEmpty {
            let removed = text.dropFirst(before.count)
            guard !removed.contains(where: \.isNewline), before.last?.isNewline == false else { return nil }
            dx = -CGFloat(TemplateMatch.lineWidth(String(removed), font: font))
        } else {
            return nil
        }
        let x = frame.minX + look.caretOffset + dx
        guard x >= frame.minX, x <= frame.maxX + look.rightLimitMargin else { return nil }
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let baseline = frame.minY + look.baselineOffset
        return CGRect(x: x, y: baseline - descent, width: 1, height: ascent + descent)
    }
}
