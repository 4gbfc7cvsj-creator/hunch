import CoreGraphics
import CoreText
import Foundation

/// Where the caret sits in a capture of a field that reports no text positions (the new Discord's
/// message box, Chrome's address bar), read off the pixels rather than worked out from our font.
/// Ghosts are only placed with the caret at the end of the text, so the caret sits where the
/// typed text's ink ends, on whatever line that is:
/// 1. the last few typed words are found in the capture (short enough that our face's width,
///    a percent or two off the host's, doesn't add up), on the field's lowest line showing them;
/// 2. the caret is read from the ink right there: the host's own caret bar when it is drawn,
///    else the end of the last letter plus its side bearing and any trailing spaces.
/// No match at the end (a capture taken before the host painted the newest letters, the
/// placeholder, something else drawn after the text) finds nothing.
public struct InkCaretFind: Sendable, Equatable {
    /// Caret x, pixel columns from the capture's left edge.
    public var caretColumn: Double
    /// Baseline of the caret's line, pixel rows from the top (sub-pixel).
    public var baselineRow: Double
    /// Font size the words matched at, in points.
    public var pointSize: CGFloat
    /// Pen x where the field's text starts, when the words matched were all of it (one line).
    public var lineStartColumn: Double?
    /// The match's score (`TextLocation.score`).
    public var score: Double
    /// True when the caret came from the host's own caret bar.
    public var hostCaret: Bool
}

public enum InkCaret {
    /// Longest text matched: about 30 characters drift well under a pixel from the host's width.
    public static let tailMaxCharacters = 32
    /// Letters the longer tail reaches for, so it shows in one place only.
    public static let tailMinVisible = 12
    /// Fewest letters worth matching at all.
    public static let minimumVisible = 3
    /// Fits below this aren't the typed words (tuned with the tests: the same words in a face a
    /// percent or two wider score 0.85+, the words one letter short or other text well under).
    public static let minimumScore = 0.72

    public struct Tail: Sendable, Equatable {
        public var text: String
        /// True when the tail is the field's whole text (so it starts at the line start).
        public var isWholeText: Bool
    }

    /// The typed text's end to look for, longest first: the last line's last ~12+ letters at a
    /// word start (all of the line when short), then only its last word (two when the last is
    /// tiny), for a wrapped line that starts inside the longer one. Trailing spaces stay on both.
    /// Empty when the caret starts an empty line or too little is typed.
    public static func tails(before: String) -> [Tail] {
        guard let last = before.last, !last.isNewline else { return [] }
        let line = String(before.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
            .replacingOccurrences(of: "\t", with: " ")
        let whole = !before.contains(where: \.isNewline)
        func visible(_ s: Substring) -> Int { s.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) } }
        // Word starts, last first.
        var starts: [String.Index] = []
        var i = line.endIndex
        while i > line.startIndex {
            let j = line.index(before: i)
            if !line[j].isWhitespace, j == line.startIndex || line[line.index(before: j)].isWhitespace { starts.append(j) }
            i = j
        }
        var out: [Tail] = []
        func add(_ s: Substring) {
            guard visible(s) >= minimumVisible, !out.contains(where: { $0.text == String(s) }) else { return }
            out.append(Tail(text: String(s), isWholeText: whole && s.startIndex == line.startIndex))
        }
        if line.count <= tailMaxCharacters {
            add(line[...])
        } else {
            var chosen: Substring?
            for start in starts {
                let s = line[start...]
                if s.count > tailMaxCharacters { break }
                chosen = s
                if visible(s) >= tailMinVisible { break }
            }
            add(chosen ?? Substring(String(line.suffix(tailMaxCharacters))))
        }
        if let lastStart = starts.first {
            var s = line[lastStart...]
            if visible(s) < 4, starts.count > 1 { s = line[starts[1]...] }
            if s.count <= tailMaxCharacters { add(s) }
            // The last word alone: a line just wrapped holds only it.
            add(line[lastStart...])
        }
        return out
    }

    /// The caret in a capture.
    /// - Parameters:
    ///   - gray: capture luminance, `width * height`, row-major from the top.
    ///   - scale: pixels per point.
    ///   - before: the field's whole text before the caret (the caret ends it).
    ///   - sizes: font sizes to try, points.
    ///   - preferRows: the field's rows in the capture: a match whose baseline is inside them wins
    ///     over one outside (a dropdown under Chrome's address bar repeats the typed text), and the
    ///     lowest such line wins (the caret's line ends a wrapped field). Nil: best score anywhere.
    ///   - fieldColumns: the field's columns in the capture, where its text lines are looked for
    ///     (`TemplateMatch.Ink`); nil: the whole capture.
    public static func find(gray: [UInt8], width: Int, height: Int, scale: CGFloat, before: String,
                            sizes: [CGFloat], font: (CGFloat) -> CTFont,
                            preferRows: ClosedRange<Double>?, fieldColumns: ClosedRange<Int>? = nil) -> InkCaretFind? {
        let tails = tails(before: before)
        guard !tails.isEmpty, scale > 0, !sizes.isEmpty,
              let ink = TemplateMatch.Ink(gray: gray, width: width, height: height, rowColumns: fieldColumns)
        else { return nil }
        var sizes = sizes
        for tail in tails {
            let found = TemplateMatch.locateAll(ink, scale: scale, text: tail.text, sizes: sizes, font: font)
            // A shorter tail is tried at about the size the longer one fitted (a couple of words
            // fit too many sizes on their own).
            if let best = found.max(by: { $0.score < $1.score }), best.score >= 0.5 {
                let s = best.pointSize
                sizes = [s - 0.5, s - 0.25, s, s + 0.25, s + 0.5]
            }
            let fits = found.filter { $0.score >= minimumScore && $0.trailingInk <= TemplateMatch.maximumTrailingInk }
            guard let chosen = choose(fits, preferRows: preferRows, scale: scale),
                  let caret = refine(ink, scale: scale, location: chosen, tail: tail.text, font: font(chosen.pointSize))
            else { continue }
            return InkCaretFind(caretColumn: caret.column, baselineRow: chosen.baselineRow, pointSize: chosen.pointSize,
                                lineStartColumn: tail.isWholeText ? chosen.startColumn : nil, score: chosen.score,
                                hostCaret: caret.hostCaret)
        }
        return nil
    }

    /// The match on the lowest line inside the preferred rows (the better score on that line),
    /// else the best confident one anywhere.
    static func choose(_ fits: [TextLocation], preferRows: ClosedRange<Double>?, scale: CGFloat) -> TextLocation? {
        if let rows = preferRows {
            let inside = fits.filter { rows.contains($0.baselineRow) }
            if let lowest = inside.map(\.baselineRow).max() {
                return inside.filter { lowest - $0.baselineRow <= Double($0.pointSize * scale) * 0.4 }
                    .max { $0.score < $1.score }
            }
        }
        return fits.filter { $0.score >= TemplateMatch.minimumLocateScore }.max { $0.score < $1.score }
    }

    /// The caret from the ink at a match's end (pixel column), or nil when the ink there doesn't
    /// end about where the matched words should (something else is drawn there).
    static func refine(_ ink: TemplateMatch.Ink, scale: CGFloat, location: TextLocation, tail: String,
                       font: CTFont) -> (column: Double, hostCaret: Bool)? {
        let px = Double(scale)
        let em = Double(location.pointSize) * px
        guard em > 2 else { return nil }
        var trimmed = Substring(tail)
        while trimmed.last?.isWhitespace == true { trimmed = trimmed.dropLast() }
        guard !trimmed.isEmpty else { return nil }
        let glyphs = TemplateMatch.inkWidth(String(trimmed), font: font) * px
        let advance = TemplateMatch.lineWidth(String(trimmed), font: font) * px
        let spaces = max(0, TemplateMatch.lineWidth(tail, font: font) * px - advance)
        let expectedGlyphEnd = location.startColumn + glyphs
        let width = ink.width, height = ink.height
        let top = max(0, Int((location.baselineRow - em * 0.85).rounded(.down)))
        let bottom = min(height - 1, Int((location.baselineRow + em * 0.35).rounded(.up)))
        guard top < bottom else { return nil }
        func strength(_ x: Int) -> Int {
            var peak = 0
            for y in top...bottom { peak = max(peak, abs(Int(ink.gray[y * width + x]) - ink.background)) }
            return peak
        }
        let textFrom = max(0, Int(location.startColumn.rounded())), textTo = min(width - 1, Int(expectedGlyphEnd.rounded()))
        guard textFrom < textTo else { return nil }
        var strongest = 0
        for x in textFrom...textTo { strongest = max(strongest, strength(x)) }
        guard strongest >= 24 else { return nil }
        let threshold = max(12, strongest / 3)
        // Inked column runs from a little before the words' expected end to past the caret.
        let from = max(textFrom, Int((expectedGlyphEnd - em * 0.6).rounded()))
        let to = min(width - 1, Int((location.endColumn + em * 0.6).rounded()))
        guard from < to else { return nil }
        var runs: [ClosedRange<Int>] = []
        var runStart: Int?
        for x in from...to {
            if strength(x) >= threshold {
                if runStart == nil { runStart = x }
            } else if let s = runStart {
                runs.append(s...(x - 1))
                runStart = nil
            }
        }
        if let s = runStart { runs.append(s...to) }
        guard var last = runs.last else { return nil }
        let pen = { (glyphEnd: Double) in glyphEnd + (advance - glyphs) + spaces }
        // The host's caret bar: thin, taller than any letter, apart from the text before it.
        if runs.count >= 2, last.count <= max(3, Int((em * 0.14).rounded())),
           Double(last.lowerBound) >= expectedGlyphEnd - em * 0.15,
           verticalExtent(ink, columns: last, rows: top...bottom, threshold: threshold) >= em * 0.95 {
            let bar = Double(last.lowerBound + last.upperBound) / 2
            let glyphEnd = Double(runs[runs.count - 2].upperBound + 1)
            if abs(glyphEnd - expectedGlyphEnd) <= em * 0.5, abs(bar - pen(glyphEnd)) <= em * 0.5 {
                return (bar, true)
            }
            last = runs[runs.count - 2]
        }
        let glyphEnd = Double(last.upperBound + 1)
        guard abs(glyphEnd - expectedGlyphEnd) <= em * 0.5 else { return nil }
        return (pen(glyphEnd), false)
    }

    /// Rows from the top to the bottom of the ink in `columns`, pixels.
    static func verticalExtent(_ ink: TemplateMatch.Ink, columns: ClosedRange<Int>, rows: ClosedRange<Int>,
                               threshold: Int) -> Double {
        var lo = Int.max, hi = Int.min
        for y in rows {
            for x in columns where abs(Int(ink.gray[y * ink.width + x]) - ink.background) >= threshold {
                lo = min(lo, y); hi = max(hi, y)
            }
        }
        return hi >= lo ? Double(hi - lo + 1) : 0
    }
}
