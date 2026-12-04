import CoreGraphics
import CoreText
import Foundation
import HunchCore

/// Google Docs draws its pages on a canvas. Accessibility only sees a hidden "Document content"
/// box: off-screen in Safari (near y = -9880), a 1 pt strip at the page's top-left in Chrome. With
/// Docs' braille support on, that box holds the paragraph and a real caret index, but no caret
/// position on screen, so the caret is found from the screen (`DocsCaretLocator`). Without braille
/// support the box holds only zero-width spaces and nothing can be read.
public enum DocsCanvas {
    public static let host = "docs.google.com"
    /// Sites drawn on a canvas with the hidden box: Slides (and Drawings) use the same box; with
    /// `GoogleAppSites` on they report their own sites.
    public static let canvasSites: Set<String> = [host, "slides.google.com", "drawings.google.com"]

    /// Settings' warning on a site's page (job 121): one of the canvas sites with screen context
    /// off there (`screenContext`: the global switch and the site's own, as in effect).
    public static func showsScreenContextWarning(site: String?, screenContext: Bool) -> Bool {
        guard let site = site?.lowercased() else { return false }
        return canvasSites.contains(site) && !screenContext
    }

    /// True for the hidden input box of a Docs document: on docs.google.com, with a frame that is
    /// a sliver or on no display. Shape, not the box's title, so Docs in any language counts.
    /// - Parameters:
    ///   - fieldFrame: the field's frame, AppKit global coordinates.
    ///   - displays: every display's frame, AppKit global coordinates (`NSScreen.frame`).
    public static func isHiddenInputBox(urlHost: String?, fieldFrame: CGRect?, displays: [CGRect]) -> Bool {
        guard let site = urlHost?.lowercased(), canvasSites.contains(site), let frame = fieldFrame else { return false }
        if frame.height <= 3 { return true }
        guard !displays.isEmpty else { return false }
        return !displays.contains { $0.intersects(frame) }
    }

    /// Whether suggestions may show in a field. Google's hidden box (Docs, Slides, Drawings) needs
    /// screen context: the caret is found by capturing the window, so with screen context off (the
    /// global switch or the site's own) that box gets no suggestions (the user, 2026-12-04, job 121).
    /// Any other field is not affected.
    public static func suggestionsAllowed(isDocsBox: Bool, screenContext: Bool) -> Bool {
        !isDocsBox || screenContext
    }

    /// True when the box holds only Docs' zero-width placeholder: braille support is off, so Docs
    /// shares none of the document's text. An empty box (an empty document with braille support
    /// on) doesn't count.
    public static func isBrailleOff(before: String, after: String) -> Bool {
        let text = before + after
        guard text.unicodeScalars.contains(zeroWidthSpace) else { return false }
        return text.unicodeScalars.allSatisfy { $0 == zeroWidthSpace || CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    static let zeroWidthSpace: Unicode.Scalar = "\u{200B}"

    /// The paragraph's text before the caret: what follows the last line break, without the
    /// zero-width spaces Docs keeps in the box.
    public static func paragraphBefore(_ before: String) -> String {
        let paragraph = before.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? before
        return paragraph.replacingOccurrences(of: "\u{200B}", with: "")
    }

    // MARK: Finding the caret's line

    /// A screen line that shows the end of the paragraph before the caret.
    public struct LineMatch: Sendable, Equatable {
        /// The line's box, global top-left coordinates (as `OCRLine.rect`).
        public var rect: CGRect
        /// The paragraph's own text on that line, up to the caret (the user's characters, not OCR's).
        public var text: String
        /// How closely OCR's reading matches `text`, 0...1.
        public var similarity: Double
    }

    /// Fewest characters on the caret's line worth matching: shorter text fits too many lines.
    public static let minimumLineCharacters = 4
    /// Least similarity between OCR's line and the paragraph's end that counts as the same text.
    public static let minimumSimilarity = 0.85
    /// A runner-up this close to the best line makes the match ambiguous (the same words twice).
    public static let ambiguityMargin = 0.05

    /// Least height of an OCR line, as a share of the box's reported font size, that can be the
    /// caret's text: Docs' zoom goes down to 50 % and Slides' Fit rarely below 40 %. Smaller lines are
    /// copies of the text drawn small: the slide thumbnails in Slides' filmstrip (a fifth of the
    /// slide, 2026-12-02: the title's line read the same at 11 pt as at 54 pt, so neither was
    /// picked, or the thumbnail was), Docs' outline.
    public static let minimumLineHeightShare: CGFloat = 0.3

    /// `lines` without those too small for text at `reportedSize` (the box's font size before zoom).
    public static func linesTallEnough(_ lines: [OCRLine], reportedSize: CGFloat?) -> [OCRLine] {
        guard let size = reportedSize, size > 0 else { return lines }
        return lines.filter { $0.rect.height >= size * minimumLineHeightShare }
    }

    /// The OCR line that ends with the caret: the line whose text matches the end of the paragraph
    /// before the caret. Nil when no line matches well enough or two lines match about as well.
    public static func caretLine(paragraphBefore paragraph: String, lines: [(text: String, rect: CGRect)]) -> LineMatch? {
        let target = Array(paragraph)
        guard target.filter({ !$0.isWhitespace }).count >= minimumLineCharacters else { return nil }
        var scored: [LineMatch] = []
        for line in lines {
            let seen = normalized(line.text)
            guard seen.filter({ !$0.isWhitespace }).count >= minimumLineCharacters else { continue }
            // The paragraph's text on this line is a suffix of about OCR's length (OCR drops or
            // merges a space or two): try lengths around it and keep the closest.
            var best: (similarity: Double, length: Int)?
            let lo = max(1, Int(Double(seen.count) * 0.8)), hi = min(target.count, Int((Double(seen.count) * 1.25).rounded(.up)))
            guard lo <= hi else { continue }
            for length in lo...hi {
                let suffix = normalized(String(target.suffix(length)))
                let s = similarity(suffix, seen)
                if best == nil || s > best!.similarity { best = (s, length) }
            }
            guard let b = best, b.similarity >= minimumSimilarity else { continue }
            scored.append(LineMatch(rect: line.rect, text: String(target.suffix(b.length)), similarity: b.similarity))
        }
        scored.sort { $0.similarity > $1.similarity }
        guard let first = scored.first else { return nil }
        if scored.count > 1, scored[1].similarity >= first.similarity - ambiguityMargin { return nil }
        // The line must start at a word: a fit that cuts a word in half read only part of the line.
        if first.text.count < target.count, let edge = first.text.first, !edge.isWhitespace,
           let before = target.dropLast(first.text.count).last, !before.isWhitespace { return nil }
        return first
    }

    /// The paragraph's text after the caret: up to the next line break, without zero-width spaces.
    public static func paragraphAfter(_ after: String) -> String {
        let paragraph = after.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? after
        return paragraph.replacingOccurrences(of: "\u{200B}", with: "")
    }

    /// A screen line holding the caret inside a paragraph: the paragraph's text on that line before
    /// the caret (`before`, may be empty only when the caret starts the line) and after it.
    public struct MidLineMatch: Sendable, Equatable {
        public var rect: CGRect
        public var before: String
        public var after: String
        public var similarity: Double
        public var text: String { before + after }
    }

    /// The OCR line that holds the caret when there is text after it in the paragraph: the line
    /// whose text best matches a stretch of the paragraph that starts and ends at word breaks and
    /// spans the caret. Nil when nothing matches well enough or two lines match about as well.
    public static func caretLine(paragraphBefore: String, paragraphAfter: String,
                                 lines: [(text: String, rect: CGRect)]) -> MidLineMatch? {
        if paragraphAfter.isEmpty {
            return caretLine(paragraphBefore: paragraphBefore, lines: lines)
                .map { MidLineMatch(rect: $0.rect, before: $0.text, after: "", similarity: $0.similarity) }
        }
        let before = Array(paragraphBefore), after = Array(paragraphAfter)
        let target = before + after
        let caret = before.count
        var scored: [MidLineMatch] = []
        for line in lines {
            let seen = normalized(line.text)
            guard seen.filter({ !$0.isWhitespace }).count >= minimumLineCharacters else { continue }
            // The stretch is at most a little longer than OCR's line and holds the caret.
            let reach = Int((Double(seen.count) * 1.25).rounded(.up)) + 2
            let lo = max(0, caret - reach), hi = min(target.count, caret + reach)
            let window = Array(target[lo..<hi])
            guard let fit = bestStretch(seen, in: window) else { continue }
            let start = lo + fit.start, end = lo + fit.end
            // Holds the caret, starts and ends at word breaks, enough of it before the caret.
            guard start < caret || (start == caret && start > 0 && target[start - 1].isWhitespace),
                  end >= caret,
                  start == 0 || target[start - 1].isWhitespace || target[start].isWhitespace,
                  end == target.count || target[end].isWhitespace || target[end - 1].isWhitespace
            else { continue }
            let similarity = 1 - Double(fit.cost) / Double(max(seen.count, end - start))
            guard similarity >= minimumSimilarity else { continue }
            scored.append(MidLineMatch(rect: line.rect, before: String(target[start..<caret]),
                                       after: String(target[caret..<end]), similarity: similarity))
        }
        scored.sort { $0.similarity > $1.similarity }
        guard let first = scored.first,
              first.before.filter({ !$0.isWhitespace }).count + first.after.filter({ !$0.isWhitespace }).count
                >= minimumLineCharacters else { return nil }
        if scored.count > 1, scored[1].similarity >= first.similarity - ambiguityMargin { return nil }
        return first
    }

    /// Where `seen` (normalized) fits best inside `window` (raw characters, compared normalized per
    /// character): edit distance with free start and end in the window. Returns the stretch
    /// `start..<end` of `window` and its cost.
    static func bestStretch(_ seen: [Character], in window: [Character]) -> (start: Int, end: Int, cost: Int)? {
        guard !seen.isEmpty, !window.isEmpty else { return nil }
        let w = window.map { c -> Character in
            if c.isWhitespace || c == "\u{00A0}" { return " " }
            return Character(c.lowercased())
        }
        let n = w.count
        // cost[j] / from[j]: best alignment of seen[0..<i] ending at window position j, and where it began.
        var cost = [Int](repeating: 0, count: n + 1)
        var from = Array(0...n)
        for i in 1...seen.count {
            var next = [Int](repeating: 0, count: n + 1)
            var nextFrom = [Int](repeating: 0, count: n + 1)
            next[0] = i
            nextFrom[0] = 0
            for j in 1...n {
                let substitute = cost[j - 1] + (seen[i - 1] == w[j - 1] ? 0 : 1)
                let skipSeen = cost[j] + 1
                let skipWindow = next[j - 1] + 1
                if substitute <= skipSeen && substitute <= skipWindow {
                    next[j] = substitute; nextFrom[j] = from[j - 1]
                } else if skipSeen <= skipWindow {
                    next[j] = skipSeen; nextFrom[j] = from[j]
                } else {
                    next[j] = skipWindow; nextFrom[j] = nextFrom[j - 1]
                }
            }
            cost = next
            from = nextFrom
        }
        // Lowest cost; on a tie, an end at a word break (an OCR slip in the last letter costs the
        // same whether that letter is matched or left out).
        func atBreak(_ j: Int) -> Bool { j == n || w[j] == " " }
        var best = 1
        for j in 1...n where cost[j] < cost[best] || (cost[j] == cost[best] && atBreak(j) && !atBreak(best)) { best = j }
        // Trim spaces the alignment took in at either end.
        var start = from[best], end = best
        while start < end, w[start] == " " { start += 1 }
        while end > start, w[end - 1] == " " { end -= 1 }
        return (start, end, cost[best])
    }

    /// The right edge of the text column the caret's line sits in, from the other lines on screen,
    /// or nil when they don't tell. The hidden box is no guide: in Chrome it starts at the editor's
    /// left (x 1504 for a column at 1854, pageless, 2026-12-02), not at the text.
    /// - When the paragraph wrapped onto this line, the line above ended at most one word short of
    ///   the edge: the edge lies before that line's end plus a space and this line's first word.
    /// - Otherwise, a line in the same column that wrapped (the document goes on after its text in
    ///   the same paragraph) and reaches further shows the column is at least that wide; give it a
    ///   few ems more, since a wrapped line stops short of the edge by up to a word. A line that ends
    ///   its paragraph says nothing about the edge: a short paragraph above isn't the margin
    ///   (2026-12-02 report: a shorter first line made the second line's suggestion a chip).
    /// - Parameters:
    ///   - line: the caret's line (`LineMatch.rect`, global top-left points).
    ///   - lineText: the paragraph's text on that line; `wrapped`: the paragraph has text on lines above.
    ///   - startX: where that line's text starts (from the fit, same x axis as the rects).
    ///   - lines: OCR's lines (text and rect).
    ///   - document: the box's text (before and after the caret), to tell wrapped lines from
    ///     paragraph ends.
    ///   - measure: width of a string in the line's font, in points.
    public static func columnRight(line: CGRect, lineText: String, wrapped: Bool, startX: CGFloat, em: CGFloat,
                                   lines: [(text: String, rect: CGRect)], document: String,
                                   measure: (String) -> CGFloat) -> CGFloat? {
        let tolerance = max(3, em * 0.6)
        let others = lines.filter { abs($0.rect.minX - startX) <= tolerance && $0.rect != line }
        let column = others.map(\.rect)
        if wrapped, let above = column.filter({ line.midY - $0.midY > line.height * 0.5
                                                    && line.midY - $0.midY < line.height * 1.8 })
                                       .min(by: { line.midY - $0.midY < line.midY - $1.midY }),
           let firstWord = lineText.split(separator: " ").first {
            return max(above.maxX + measure(" " + firstWord), line.maxX)
        }
        let paragraphs = document.replacingOccurrences(of: "\u{200B}", with: "")
            .split(separator: "\n").map { Array($0) }
        // Widest first; a few tries are enough (each one searches the document).
        let wider = others.filter { $0.rect.maxX > line.maxX + em }.sorted { $0.rect.maxX > $1.rect.maxX }
        if let widest = wider.prefix(4).first(where: { wrapsInDocument($0.text, paragraphs: paragraphs) }) {
            return widest.rect.maxX + em * 2.5
        }
        return nil
    }

    /// Whether OCR's line `text` is a stretch of one of `paragraphs` with more of that paragraph
    /// after it (the line wrapped), judged by the closest fit. False when the closest fit ends its
    /// paragraph or nothing fits well enough.
    static func wrapsInDocument(_ text: String, paragraphs: [[Character]]) -> Bool {
        let seen = normalized(text)
        guard seen.filter({ !$0.isWhitespace }).count >= minimumLineCharacters else { return false }
        var best: (similarity: Double, wraps: Bool)?
        for paragraph in paragraphs where Double(paragraph.count) >= Double(seen.count) * 0.8 {
            guard let fit = bestStretch(seen, in: paragraph) else { continue }
            let similarity = 1 - Double(fit.cost) / Double(max(seen.count, fit.end - fit.start))
            // More words after the fit (not just trailing spaces or a stray letter OCR missed).
            let rest = paragraph[fit.end...].filter { !$0.isWhitespace && $0 != "\u{00A0}" }
            if best == nil || similarity > best!.similarity { best = (similarity, rest.count >= 2) }
        }
        guard let b = best, b.similarity >= minimumSimilarity else { return false }
        return b.wraps
    }

    /// Lowercased, with runs of whitespace (no-break spaces included) as one space, trimmed.
    static func normalized(_ s: String) -> [Character] {
        var out: [Character] = []
        for c in s.lowercased() {
            if c.isWhitespace || c == "\u{00A0}" {
                if let last = out.last, last != " " { out.append(" ") }
            } else if c != "\u{200B}" {
                out.append(c)
            }
        }
        while out.last == " " { out.removeLast() }
        while out.first == " " { out.removeFirst() }
        return out
    }

    /// 1 - edit distance / longer length.
    static func similarity(_ a: [Character], _ b: [Character]) -> Double {
        let longest = max(a.count, b.count)
        guard longest > 0 else { return 1 }
        return 1 - Double(editDistance(a, b)) / Double(longest)
    }

    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}

/// Where the caret's line sits in a Docs document, found on screen. The caret for later text on
/// that line is the line start plus the width of the paragraph's text from the line start.
public struct DocsLineAnchor: Sendable, Equatable {
    /// Pen x where the line starts, AppKit global points.
    public var startX: CGFloat
    /// Baseline, AppKit global points.
    public var baseline: CGFloat
    /// Font size the line matched at, in screen points (Docs' size times its zoom).
    public var pointSize: CGFloat
    /// Rightmost caret x before the line is assumed to have wrapped or scrolled (AppKit).
    public var rightLimit: CGFloat
    /// Characters of the paragraph before the line start, and a hash of them: if those change,
    /// the line may start elsewhere and the anchor no longer holds.
    public var lineStart: Int
    public var prefixHash: Int
    /// The face the line fitted in, when the host named none (Chrome): what to measure and draw with.
    public var face: FontHint?
    /// OCR's box for the line (global top-left points), where the next look reads first.
    public var screenLine: CGRect?
    /// How the line is aligned: a centered line (Slides titles, centered Docs paragraphs) moves its
    /// start left by half of what is typed, a right-aligned one by all of it. Left until two looks
    /// at the same line show otherwise (`inferAlignment`).
    public var alignment: Alignment = .left
    /// True once two looks agreed on `alignment`; until then the line is looked at again sooner.
    public var alignmentKnown = false
    /// The paragraph's text on the line when it was fitted at `startX`.
    public var fittedText: String

    public enum Alignment: String, Sendable, Equatable {
        case left, center, right
        /// How much of a width change moves the line's start left.
        var shift: CGFloat {
            switch self {
            case .left: 0
            case .center: 0.5
            case .right: 1
            }
        }
    }

    public init(startX: CGFloat, baseline: CGFloat, pointSize: CGFloat, rightLimit: CGFloat, paragraph: String,
                lineText: String) {
        self.startX = startX
        self.baseline = baseline
        self.pointSize = pointSize
        self.rightLimit = rightLimit
        fittedText = lineText
        lineStart = max(0, paragraph.count - lineText.count)
        prefixHash = Self.hash(String(paragraph.prefix(lineStart)))
    }

    /// Smallest change in the line's width that tells its alignment: a few characters, so a pixel
    /// of OCR or fit noise in the start can't pass for a shift.
    public static let alignmentMinimumChange: CGFloat = 8
    /// How far the start's shift may be from what an alignment predicts, as a share of the change.
    public static let alignmentTolerance: CGFloat = 0.2

    /// The alignment two looks at the same line show (Slides centers its titles; Docs paragraphs
    /// can be centered or right-aligned): how far the line's start moved against how much its text
    /// grew or shrank. Nil when they aren't the same line, the text barely changed, or the shift
    /// fits no alignment.
    /// - Parameter measure: width of a string in the line's font, in points.
    public static func inferAlignment(previous: DocsLineAnchor, current: DocsLineAnchor,
                                      measure: (String) -> CGFloat) -> Alignment? {
        guard previous.lineStart == current.lineStart, previous.prefixHash == current.prefixHash,
              abs(previous.baseline - current.baseline) < max(2, current.pointSize * 0.2),
              abs(previous.pointSize - current.pointSize) < 0.5 else { return nil }
        let change = measure(current.fittedText) - measure(previous.fittedText)
        guard abs(change) >= alignmentMinimumChange else { return nil }
        let moved = (previous.startX - current.startX) / change
        return [Alignment.left, .center, .right].first { abs(moved - $0.shift) <= alignmentTolerance }
    }

    static func hash(_ s: String) -> Int {
        var h = Hasher()
        h.combine(s)
        return h.finalize()
    }

    /// The text column as a field frame (AppKit global): from the line start to `rightLimit`, one
    /// line tall around the baseline. Room checks stop the ghost at the column's edge, not at the
    /// hidden box's.
    public var columnFrame: CGRect {
        CGRect(x: startX, y: baseline - pointSize * 0.3, width: max(1, rightLimit - startX), height: pointSize * 1.2)
    }

    /// The paragraph's text on the anchored line, or nil when the text before the line changed.
    public func lineText(paragraph: String) -> String? {
        guard paragraph.count >= lineStart, Self.hash(String(paragraph.prefix(lineStart))) == prefixHash else { return nil }
        return String(paragraph.dropFirst(lineStart))
    }

    /// Caret rect (AppKit global) after the paragraph's current text, or nil when the anchor no
    /// longer holds (text before the line changed, or the line ran past where it can stay on one line).
    public func caret(paragraph: String, font: CTFont) -> CGRect? {
        guard let text = lineText(paragraph: paragraph) else { return nil }
        let width = CGFloat(TemplateMatch.lineWidth(text, font: font))
        var start = startX
        if alignment != .left {
            start -= alignment.shift * (width - CGFloat(TemplateMatch.lineWidth(fittedText, font: font)))
        }
        let x = start + width
        guard x <= rightLimit else { return nil }
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        return CGRect(x: x, y: baseline - descent, width: 1, height: ascent + descent)
    }
}
