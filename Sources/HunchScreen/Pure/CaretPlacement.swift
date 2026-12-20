import CoreGraphics
import CoreText
import Foundation
import HunchCore

/// Where the ghost goes when the field's reader could only estimate the caret
/// (`SuggestionCoordinator.placedGeometry` / `effectGeometry`): after the typed line found on
/// screen (`TypedCaret`, else this app's saved line start, `TypedTextAnchor`), after Google Docs'
/// line found on screen (`DocsLineAnchor`), or, for dictation's effect, where this app's text starts
/// in an empty field (`EmptyFieldStart`). "Nowhere" (no ghost) when an estimate could land over typed
/// text, or Docs' line isn't found yet.
///
/// Pure: the coordinator passes what it holds for the field (only the field's own look and Docs
/// line), and a font maker.
public struct CaretPlacement {
    public typealias FontMaker = (_ hint: FontHint?, _ size: CGFloat) -> CTFont

    /// The field's last look's caret.
    public var live: TypedCaret?
    /// Where this app's one-line text starts in a field of this height.
    public var anchor: TypedTextAnchor?
    /// Docs: the caret's line found on screen in this field.
    public var docsAnchor: DocsLineAnchor?
    /// The read is Docs' hidden input box (`DocsCanvas.isHiddenInputBox`).
    public var isDocsBox: Bool
    /// Docs carets inside a paragraph are placed too, not only at a paragraph's end.
    public var docsMidParagraph: Bool
    /// An estimated caret could land over the field's own text (`CaretMath.estimateCoversText`).
    public var estimateCoversText: Bool
    public var font: FontMaker

    public init(live: TypedCaret? = nil, anchor: TypedTextAnchor? = nil, docsAnchor: DocsLineAnchor? = nil,
                isDocsBox: Bool = false, docsMidParagraph: Bool = true, estimateCoversText: Bool = false,
                font: @escaping FontMaker) {
        self.live = live
        self.anchor = anchor
        self.docsAnchor = docsAnchor
        self.isDocsBox = isDocsBox
        self.docsMidParagraph = docsMidParagraph
        self.estimateCoversText = estimateCoversText
        self.font = font
    }

    /// True when the caret can be placed after the field's typed text: the reader only estimated
    /// it, and the caret ends the text, after a letter (not on an empty line), with nothing selected
    /// or composing.
    public static func canPlace(_ geometry: CaretGeometry, context: TextContext) -> Bool {
        geometry.quality == .estimated && geometry.fieldFrame != nil && context.after.isEmpty
            && context.selectionLength == 0 && !context.hasMarkedText
            && context.before.last.map { !$0.isNewline } ?? false
    }

    /// A caret on no display, or a Docs line not found yet: nothing to draw at.
    public static func isNowhere(_ geometry: CaretGeometry) -> Bool {
        geometry.quality == .none && geometry.caretRect == .zero
    }

    /// `geometry` with no caret: no ghost.
    public static func nowhere(_ geometry: CaretGeometry) -> CaretGeometry {
        var out = geometry
        out.caretRect = .zero
        out.quality = .none
        return out
    }

    /// The reader's geometry, or, for a field with no text positions whose typed line was found on
    /// screen, a caret after that line ("derived", so Automatic draws inline). An estimate that
    /// could put the ghost over the field's typed text gives "nowhere" instead: no ghost rather than
    /// a card over the typed words.
    public func placed(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        if isDocsBox { return docs(geometry, context: context) }
        let placed = anchored(geometry, context: context)
        guard placed.quality == .estimated, placed.fieldFrame != nil, estimateCoversText else { return placed }
        return Self.nowhere(placed)
    }

    /// The caret after the typed text from the field's last look; before the first look, or once
    /// that look no longer places it, from where this app's one-line text starts. The reader's
    /// geometry when neither does.
    public func anchored(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        guard Self.canPlace(geometry, context: context), let frame = geometry.fieldFrame else { return geometry }
        var found: (caret: CGRect, size: CGFloat)?
        if let live {
            let size = live.look.pointSize
            found = live.caret(before: context.before, fieldFrame: frame, font: font(geometry.font, size))
                .map { ($0, size) }
        }
        if found == nil, TypedTextAnchor.isPlaceable(before: context.before), let anchor {
            found = anchor.caret(after: context.before, fieldFrame: frame, font: font(geometry.font, anchor.pointSize))
                .map { ($0, anchor.pointSize) }
        }
        guard let found else { return geometry }
        var placed = geometry
        placed.caretRect = found.caret
        placed.quality = .derived
        var hint = geometry.font ?? FontHint()
        hint.pointSize = found.size
        placed.font = hint
        return placed
    }

    /// The face Docs text is drawn and measured in: the reported one, else the one the line fitted
    /// in on screen, else Docs' default (Arial).
    public static func docsFace(_ geometry: CaretGeometry, size: CGFloat, fitted: FontHint? = nil) -> FontHint {
        var face = geometry.font ?? FontHint()
        if face.name == nil && face.family == nil {
            face.name = fitted?.name ?? "ArialMT"
            face.family = fitted?.family ?? "Arial"
        }
        face.pointSize = size
        face.sizeFactor = 1
        return face
    }

    /// Docs: the caret after the paragraph's text on the line found on screen; "nowhere" until that
    /// line is found, mid-paragraph (unless `docsMidParagraph`), or once the anchor no longer holds.
    public func docs(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        let atParagraphEnd = context.after.replacingOccurrences(of: "\u{200B}", with: "")
            .first.map(\.isNewline) ?? true
        guard atParagraphEnd || docsMidParagraph, context.selectionLength == 0, !context.hasMarkedText,
              let held = docsAnchor else { return Self.nowhere(geometry) }
        let face = Self.docsFace(geometry, size: held.pointSize, fitted: held.face)
        guard let caret = held.caret(paragraph: DocsCanvas.paragraphBefore(context.before),
                                     font: font(face, held.pointSize)) else { return Self.nowhere(geometry) }
        var placed = geometry
        placed.caretRect = caret
        placed.quality = .derived
        placed.font = face
        placed.lineStartX = nil
        // The hidden box isn't the text column (it starts at the editor's left in Chrome): room
        // checks stop at the column found on screen instead.
        placed.fieldFrame = held.columnFrame
        return placed
    }

    /// The caret for drawing dictation's effect: `placed`, or in an empty field that only has an
    /// estimate, where this app's text was seen to start (`start` looks it up by the field's frame).
    public func effect(_ geometry: CaretGeometry, context: TextContext,
                       start lookup: (_ field: CGRect) -> EmptyFieldStart?) -> CaretGeometry {
        let placed = self.placed(geometry, context: context)
        // Docs: the caret is only where its line was found on screen, never the hidden box.
        guard placed.quality < .derived, !isDocsBox, let field = placed.fieldFrame,
              context.before.isEmpty, context.after.allSatisfy(\.isNewline),
              let start = lookup(field), start.fits(in: field) else { return placed }
        var out = placed
        out.caretRect = start.caret(in: field)
        out.lineStartX = out.caretRect.minX
        out.quality = .derived
        return out
    }
}
