import CoreGraphics
import HunchCore

/// Pure geometry helpers. All rects are AppKit global coordinates (origin bottom-left).
public enum OverlayLayout {
    public static let minFontSize: CGFloat = 9
    public static let maxFontSize: CGFloat = 40
    public static let cardFontSize: CGFloat = 13
    public static let cardGap: CGFloat = 8
    public static let cardPaddingX: CGFloat = 6
    public static let cardPaddingY: CGFloat = 4
    public static let cardMaxWidth: CGFloat = 480
    public static let inlineXOffset: CGFloat = 0.5

    /// Hinted point size when present, else caret height * 0.78; always clamped to 9...40.
    public static func fontSize(hint: CGFloat?, caretHeight: CGFloat) -> CGFloat {
        let raw: CGFloat
        if let hint, hint > 0 { raw = hint } else { raw = max(caretHeight, 0) * 0.78 }
        return min(max(raw, minFontSize), maxFontSize)
    }

    /// `fontSize(hint:caretHeight:)` multiplied by a per-app adjustment, still clamped to 9...40.
    public static func fontSize(hint: CGFloat?, caretHeight: CGFloat, adjustment: CGFloat) -> CGFloat {
        adjustedFontSize(fontSize(hint: hint, caretHeight: caretHeight), factor: adjustment)
    }

    /// `size` times a per-app factor, clamped to 9...40. A factor of 1 returns `size` untouched (the
    /// width-scaled size is not clamped today, so apps without a tweak keep exactly that size).
    public static func adjustedFontSize(_ size: CGFloat, factor: CGFloat) -> CGFloat {
        guard factor != 1 else { return size }
        return min(max(size * factor, minFontSize), maxFontSize)
    }

    /// Caret baseline: caret bottom, plus half of any line-box height beyond the font's own
    /// ascender + descender (web engines split that leading above and below the glyphs; TextKit's
    /// boxes are close to the natural height, so the term is ~0 there), plus the descender depth.
    /// `offset` is a per-app shift in points, positive = up.
    public static func baselineY(caretRect: CGRect, descender: CGFloat, ascender: CGFloat = 0,
                                 offset: CGFloat = 0) -> CGFloat {
        let natural = ascender + abs(descender)
        let halfLeading = ascender > 0 ? max(0, caretRect.height - natural) / 2 : 0
        return caretRect.minY + halfLeading + abs(descender) + offset
    }

    /// Inline baseline: the calibrated height above the caret bottom when measured, else
    /// `baselineY`; the per-app `offset` (positive = up) is added on top, so the two compose.
    public static func inlineBaselineY(caretRect: CGRect, measuredBaseline: CGFloat?, descender: CGFloat,
                                       ascender: CGFloat, offset: CGFloat = 0) -> CGFloat {
        if let measuredBaseline { return caretRect.minY + measuredBaseline + offset }
        return baselineY(caretRect: caretRect, descender: descender, ascender: ascender, offset: offset)
    }

    /// The color the ghost is tinted from: the host's text color, or nil (the default grey) when
    /// the app forces grey or reports none.
    public static func ghostColorSource(textColor: RGBAColor?, greyForced: Bool) -> RGBAColor? {
        greyForced ? nil : textColor
    }

    /// Panel origin Y so the text baseline lands on `baseline`, given the font's descent below it.
    public static func panelOriginY(baseline: CGFloat, fontDescent: CGFloat) -> CGFloat {
        baseline - abs(fontDescent)
    }

    /// Point size whose x-height equals a measured host x-height, or nil when that would differ from
    /// `current` by more than the plausible range (a mismeasurement).
    public static func sizeMatching(xHeight: CGFloat, fontXHeightPerPoint: CGFloat, current: CGFloat) -> CGFloat? {
        guard fontXHeightPerPoint > 0.2, xHeight > 0 else { return nil }
        let size = xHeight / fontXHeightPerPoint
        guard size >= current * 0.75, size <= current * 1.35 else { return nil }
        return min(max(size, minFontSize), maxFontSize)
    }

    /// When the host reports its font size, a size derived from measured ink must stay close to it
    /// (web fonts differ in x-height by well under 15%); a bigger gap means the measurement caught
    /// something other than the typed text (an icon, a taller line), so it is ignored.
    public static func agreesWithReportedSize(_ size: CGFloat, reported: Double?) -> Bool {
        guard let reported, reported > 0 else { return true }
        let ratio = size / CGFloat(reported)
        return ratio >= 0.85 && ratio <= 1.18
    }

    /// Inline panel origin X: just right of the caret.
    public static func inlineX(caretRect: CGRect) -> CGFloat { caretRect.maxX + inlineXOffset }

    /// Width left for inline text between `x` and the screen's right edge.
    public static func availableWidth(fromX x: CGFloat, visibleFrame: CGRect) -> CGFloat {
        max(0, visibleFrame.maxX - x)
    }

    /// Width left for ghost text starting at `x`: up to the screen's right edge, and up to the
    /// field's right edge when the caret sits inside the field (the host wraps there, so text drawn
    /// past it spills over the field's border and buttons). A field the caret is outside of (a
    /// misreported or scrolled frame) is ignored rather than hiding the suggestion.
    public static func availableWidth(fromX x: CGFloat, visibleFrame: CGRect, fieldFrame: CGRect?,
                                      caretRect: CGRect) -> CGFloat {
        let screen = availableWidth(fromX: x, visibleFrame: visibleFrame)
        guard let field = fieldFrame, caretInField(caretRect, field: field) else { return screen }
        return min(screen, max(0, field.maxX - x))
    }

    /// Whether the caret is in the field, for stopping the ghost at the field's edge. A caret right at the
    /// field's right edge counts (crunch job 49): at the end of a full line web fields put the caret's
    /// right side on the edge itself or a few points past it (Claude desktop: caret x = field maxX − 1,
    /// 1 pt wide), and treating that as "outside" let the whole suggestion run on to the screen's edge,
    /// over the field's buttons. A caret well past the edge (more than a line height) still means a
    /// misreported frame.
    public static func caretInField(_ caret: CGRect, field: CGRect) -> Bool {
        guard field.width > 0, field.height > 0 else { return false }
        return caret.maxX >= field.minX && caret.minX <= field.maxX + max(4, caret.height)
    }

    /// The system font's average character width per point of caret height (measured 2026-11-28 for
    /// dynamic length's room; the eval's live caret rooms use the same figure). The fallback when the
    /// ghost's own font can't be measured.
    public static let averageCharacterWidthPerCaretHeight: CGFloat = 0.37

    /// Dynamic length's room: how many characters fit on the caret line between an inline ghost's start
    /// and the edge it stops at (the field's right edge, else the screen's), at least 1 so one word is
    /// always written (it shows once the line wraps). `characterWidth`: the average character width of
    /// the font the ghost is drawn in (`GhostPresenting.averageCharacterWidth`); nil = 0.37 × caret
    /// height. nil when there's nothing to measure by.
    public static func roomCharacters(caretRect: CGRect, fieldFrame: CGRect?, visibleFrame: CGRect,
                                      characterWidth: CGFloat? = nil) -> Int? {
        let perCharacter = characterWidth.flatMap { $0 > 0 ? $0 : nil } ?? caretRect.height * averageCharacterWidthPerCaretHeight
        guard perCharacter > 0 else { return nil }
        let width = availableWidth(fromX: inlineX(caretRect: caretRect), visibleFrame: visibleFrame,
                                   fieldFrame: fieldFrame, caretRect: caretRect)
        return max(1, Int(width / perCharacter))
    }

    /// The part of `text` that fits `maxWidth`, ending at a word break when one fits: the words
    /// that don't fit are the ones the host would wrap onto the next line, where they show once the
    /// typing gets there. Text with no break in the part that fits (one long word, Chinese or
    /// Japanese) is cut by character instead, so something always shows.
    public static func fitWholeWords(_ text: String, maxWidth: CGFloat, measure: (String) -> CGFloat) -> String {
        let prefix = truncate(text, maxWidth: maxWidth, measure: measure)
        guard prefix.count < text.count else { return text }
        let chars = Array(text)
        // The word that doesn't fit starts after the last space at or before the cut.
        var cut = prefix.count
        while cut > 0, !chars[cut].isWhitespace { cut -= 1 }
        let words = String(chars[0..<cut]).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return words.contains(where: { !$0.isWhitespace }) ? words : prefix
    }

    /// `fitWholeWords`, ending at a phrase rather than any word (Discord, 2026-12-12: "so i might
    /// need to", "yeah, i got my speaker, no" read like broken suggestions). When the words don't all
    /// fit: the cut moves back to the last clause break (after `,;:` or a dash, dropped; after
    /// `.!?`, kept) when that keeps at least half the words, else trailing words that can't end a
    /// phrase ("to", "the", "my", "and", "i") come off. Empty when nothing is left (only a stub
    /// would show; the whole suggestion shows once the line wraps). A cut with no word break
    /// (Chinese, Japanese, one long word) is kept as `fitWholeWords` makes it.
    public static func fitPhrase(_ text: String, maxWidth: CGFloat, measure: (String) -> CGFloat) -> String {
        phraseCut(fitWholeWords(text, maxWidth: maxWidth, measure: measure), of: text)
    }

    /// `fitPhrase` on a cut already made by `fitWholeWords`.
    static func phraseCut(_ plain: String, of text: String) -> String {
        guard plain.count < text.count else { return plain }
        let chars = Array(text)
        // A character cut (no word break fitted): nothing to move back to.
        guard chars[plain.count].isWhitespace || plain.last?.isWhitespace == true else { return plain }
        let cut = Array(plain)
        func words(_ s: [Character]) -> [Substring] { String(s).split(whereSeparator: \.isWhitespace) }
        func trimmedEnd(_ s: [Character]) -> [Character] {
            var end = s.count
            while end > 0, s[end - 1].isWhitespace { end -= 1 }
            return Array(s[0..<end])
        }
        // Trailing words that can't end a phrase.
        var wordCut = trimmedEnd(cut)
        while let last = words(wordCut).last, danglingWords.contains(last.lowercased()) {
            wordCut = trimmedEnd(Array(wordCut[0..<(wordCut.count - last.count)]))
        }
        // The last clause break: a mark followed by a space (or the cut's end).
        var clauseCut: [Character]?
        for i in stride(from: cut.count - 1, through: 0, by: -1)
        where clauseMarks.contains(cut[i]) && (i + 1 == cut.count || cut[i + 1].isWhitespace) {
            let keeps = sentenceMarks.contains(cut[i])
            let clause = trimmedEnd(Array(cut[0..<(keeps ? i + 1 : i)]))
            if !words(clause).isEmpty { clauseCut = clause }
            break
        }
        if let clauseCut, words(clauseCut).count * 2 >= words(wordCut).count { return String(clauseCut) }
        return words(wordCut).isEmpty ? "" : String(wordCut)
    }

    static let clauseMarks: Set<Character> = [",", ";", ":", ".", "!", "?", "\u{2014}", "\u{2013}", "\u{2026}",
                                              "\u{FF0C}", "\u{3002}", "\u{FF1B}", "\u{FF1A}", "\u{FF01}", "\u{FF1F}"]
    static let sentenceMarks: Set<Character> = [".", "!", "?", "\u{2026}", "\u{3002}", "\u{FF01}", "\u{FF1F}"]
    /// English words that leave a phrase hanging when it stops on them.
    static let danglingWords: Set<String> = [
        "a", "an", "the", "to", "of", "for", "with", "at", "by", "from", "into", "onto", "about", "as",
        "and", "but", "or", "nor", "so", "because", "if", "than", "that",
        "my", "your", "his", "our", "their", "its", "i", "we", "they", "he", "she",
        "i'm", "i'll", "i'd", "we're", "they're", "you're", "it's", "there's", "i\u{2019}m", "it\u{2019}s",
        "is", "are", "was", "were", "be", "been", "am", "will", "would", "can", "could", "should",
        "shall", "may", "might", "must", "do", "does", "did", "have", "has", "had", "not", "very", "just",
        "this", "these", "those", "some", "any", "every", "gonna", "wanna", "gotta",
    ]

    /// What an inline ghost shows at the field's right edge (crunch job 34). `text` is drawn plain;
    /// `chip` = true draws it on an opaque chip over whatever lies past the field's edge (the host's
    /// send and mic buttons), `shiftLeft` points to the left of the caret so it stays on screen.
    public struct EdgeFit: Equatable {
        public var text: String
        public var chip: Bool
        public var shiftLeft: CGFloat
        public init(text: String, chip: Bool = false, shiftLeft: CGFloat = 0) {
            self.text = text
            self.chip = chip
            self.shiftLeft = shiftLeft
        }
    }

    /// Characters a chip shows of text with no spaces (Chinese, Japanese, one long token).
    public static let chipChunkCharacters = 4
    /// A word longer than this is a token (a link, a path), shown like text with no spaces.
    public static let chipMaxWordCharacters = 24
    /// Room inside the chip on each side of its text.
    public static let chipPadding: CGFloat = 3

    /// `fitWholeWords`, except when not even the first word fits before the field's edge: then that
    /// word shows whole on a chip instead of cut to its first letters (the user, 2026-11-29). Text
    /// with no spaces, or a first word longer than `chipMaxWordCharacters`, keeps the character cut
    /// unless fewer than two characters fit; then its first `chipChunkCharacters` go on the chip.
    /// `screenWidth`: room from the ghost's start to the screen's right edge; a chip wider than that
    /// moves left over the typed text (`shiftLeft`). `chipEnabled` false = `fitWholeWords` only.
    public static func fitAtEdge(_ text: String, maxWidth: CGFloat, screenWidth: CGFloat,
                                 chipEnabled: Bool = true, measure: (String) -> CGFloat) -> EdgeFit {
        let plain = fitWholeWords(text, maxWidth: maxWidth, measure: measure)
        let phrase = phraseCut(plain, of: text)
        guard chipEnabled, plain.count < text.count else { return EdgeFit(text: phrase) }
        let chars = Array(text)
        // Leading spaces, then the first word.
        var start = 0
        while start < chars.count, chars[start].isWhitespace { start += 1 }
        var end = start
        while end < chars.count, !chars[end].isWhitespace { end += 1 }
        guard end > start else { return EdgeFit(text: phrase) }
        // The first word fit: the cut is at a phrase, the rest shows once the line wraps.
        if plain.count >= end { return EdgeFit(text: phrase) }
        let word = chars[start..<end]
        let spaceless = word.contains(where: isSpacelessScript) || word.count > chipMaxWordCharacters
        let chipText: String
        if spaceless {
            let fitting = plain.filter { !$0.isWhitespace }.count
            guard fitting < 2 else { return EdgeFit(text: plain) }
            chipText = String(chars[0..<min(end, start + chipChunkCharacters)])
        } else {
            chipText = String(chars[0..<end])
        }
        let width = measure(chipText) + chipPadding * 2
        return EdgeFit(text: chipText, chip: true, shiftLeft: max(0, width - max(0, screenWidth)))
    }

    /// Scripts written without spaces between words: Han (traditional and simplified), kana, Thai,
    /// Lao, Khmer, Myanmar.
    static func isSpacelessScript(_ c: Character) -> Bool {
        c.unicodeScalars.contains { s in
            if s.properties.isIdeographic { return true }
            switch s.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F,  // Hiragana, Katakana
                 0x0E00...0x0EFF,  // Thai, Lao
                 0x1000...0x109F,  // Myanmar
                 0x1780...0x17FF:  // Khmer
                return true
            default: return false
            }
        }
    }

    /// Card frame below the caret with `gap`; flips above when it would leave the bottom of `visible`.
    /// X follows the caret and is clamped into `visible`.
    public static func cardFrame(caretRect: CGRect, size: CGSize, visible: CGRect, gap: CGFloat = cardGap) -> CGRect {
        var y = caretRect.minY - gap - size.height
        if y < visible.minY { y = caretRect.maxY + gap }
        return clamp(CGRect(origin: CGPoint(x: caretRect.minX, y: y), size: size), into: visible)
    }

    /// Shifts (and, if larger than `bounds`, shrinks) `rect` to lie within `bounds`.
    public static func clamp(_ rect: CGRect, into bounds: CGRect) -> CGRect {
        var r = rect
        r.size.width = min(r.width, bounds.width)
        r.size.height = min(r.height, bounds.height)
        r.origin.x = min(max(r.minX, bounds.minX), bounds.maxX - r.width)
        r.origin.y = min(max(r.minY, bounds.minY), bounds.maxY - r.height)
        return r
    }

    /// Index of the frame to use: the one containing the caret's midpoint, else the largest
    /// intersection, else nil.
    public static func screenIndex(for caretRect: CGRect, frames: [CGRect]) -> Int? {
        let mid = CGPoint(x: caretRect.midX, y: caretRect.midY)
        if let i = frames.firstIndex(where: { $0.contains(mid) }) { return i }
        var best: (Int, CGFloat)?
        for (i, f) in frames.enumerated() {
            let inter = f.intersection(caretRect)
            let area = inter.isNull ? 0 : inter.width * inter.height
            if area > 0, area > (best?.1 ?? 0) { best = (i, area) }
        }
        return best?.0
    }

    /// Longest prefix (by Character, no ellipsis) whose measured width fits `maxWidth`.
    public static func truncate(_ text: String, maxWidth: CGFloat, measure: (String) -> CGFloat) -> String {
        if maxWidth <= 0 { return "" }
        if measure(text) <= maxWidth { return text }
        let chars = Array(text)
        var lo = 0, hi = chars.count  // invariant: prefix(lo) fits
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if measure(String(chars[0..<mid])) <= maxWidth { lo = mid } else { hi = mid - 1 }
        }
        return String(chars[0..<lo])
    }
}
