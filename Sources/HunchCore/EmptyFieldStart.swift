import CoreGraphics
import Foundation

/// Where the first line's text starts in a field, relative to the field's top-left corner (AppKit
/// space, y up). Hosts that give no caret position in an empty field (Chromium and Electron apps)
/// still give one once there is text, so it is learned while typing the first line and used to
/// place dictation's effect in that field once it is empty again.
public struct EmptyFieldStart: Codable, Equatable, Sendable {
    /// From the field's left edge to the first character.
    public var left: CGFloat
    /// From the field's top edge to the top of the caret.
    public var top: CGFloat
    public var caretHeight: CGFloat
    /// From the host's position of the first character (else measured, a little less exact).
    public var fromHost: Bool?

    public init(left: CGFloat, top: CGFloat, caretHeight: CGFloat) {
        self.left = left
        self.top = top
        self.caretHeight = caretHeight
    }

    /// Learned from an exact caret `lineWidth` points after the start of the field's first line (the
    /// text before the caret has no line break). Nil when that start falls outside the field: the
    /// text wrapped, so the caret is on a later line.
    public static func learn(caret: CGRect, field: CGRect, lineWidth: CGFloat) -> EmptyFieldStart? {
        guard caret.height > 1, field.width > 1, field.height > 1, lineWidth >= 0 else { return nil }
        // A few points outside the edge is measuring error: the text starts at the edge.
        let left = caret.minX - lineWidth - field.minX
        let top = field.maxY - caret.maxY
        guard left >= -3, left < field.width / 2, top >= 0, top + caret.height <= field.height + 1 else { return nil }
        return EmptyFieldStart(left: max(0, left), top: top, caretHeight: caret.height)
    }

    /// A field's size class, so one app's fields of different shapes (a composer and a search box in the
    /// same Electron app) each keep their own start: width in steps of 40 points, height in steps of 16.
    public static func sizeClass(of field: CGRect) -> String {
        "\(Int((field.width / 40).rounded()))x\(Int((field.height / 16).rounded()))"
    }

    /// Whether this start lies inside `field` (a start learned in another field may not).
    public func fits(in field: CGRect) -> Bool {
        left < field.width / 2 && top >= 0 && top + caretHeight <= field.height + 1
    }

    /// The caret in an empty `field`.
    public func caret(in field: CGRect) -> CGRect {
        CGRect(x: field.minX + left, y: field.maxY - top - caretHeight, width: 1, height: caretHeight)
    }
}

/// The empty-field starts learned so far, per app or site and field shape (a composer's start isn't
/// a search box's in the same app). Pure: the app saves `starts` whenever `note` keeps a new one.
public struct EmptyFieldStartBook: Equatable, Sendable {
    /// Most starts kept: past it, one (any) is forgotten to make room, not every start learned so far.
    public static let capacity = 256

    public private(set) var starts: [String: EmptyFieldStart]

    public init(_ starts: [String: EmptyFieldStart] = [:]) {
        self.starts = starts
    }

    public static func key(bundleID: String, urlHost: String?, field: CGRect) -> String {
        bundleID + "|" + (urlHost ?? "") + "|" + EmptyFieldStart.sizeClass(of: field)
    }

    public subscript(key: String) -> EmptyFieldStart? { starts[key] }

    /// Keeps `start` for `key`; true when it was kept (save the book then). A measured start never
    /// replaces one the host gave, and a move of under a point isn't worth keeping.
    public mutating func note(_ start: EmptyFieldStart, for key: String) -> Bool {
        let old = starts[key]
        if old?.fromHost == true, start.fromHost != true { return false }
        if let old, abs(old.left - start.left) < 1, abs(old.top - start.top) < 1,
           abs(old.caretHeight - start.caretHeight) < 1 { return false }
        if starts.count > Self.capacity, let drop = starts.keys.first(where: { $0 != key }) {
            starts[drop] = nil
        }
        starts[key] = start
        return true
    }
}
