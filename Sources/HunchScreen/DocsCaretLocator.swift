import AppKit
import Carbon.HIToolbox
import CoreGraphics
import HunchCore

/// Finds the caret's line in a Google Docs document on screen (`DocsCanvas`): reads the host
/// window with Vision, picks the line that shows the end of the paragraph before the caret, then
/// fits the paragraph's own text onto that line (`TemplateMatch.locate`) for the exact line start,
/// baseline and size. Keeps a few numbers (`DocsLineAnchor`), never the capture or its text.
/// Requires Screen Recording permission; does nothing without it or during Secure Input.
public final class DocsCaretLocator: Sendable {
    public init() {}

    /// Docs' default face, for a host that reports a size but no font name (Chrome).
    static let defaultFace = FontHint(family: "Arial", name: "ArialMT")

    /// Faces tried after Arial when the host names none (Chrome reports only the size, 14.66667,
    /// whatever the document's font) and Arial doesn't fit: Docs' common fonts that macOS ships.
    static let fallbackFaces: [FontHint] = [
        FontHint(family: "Times New Roman", name: "TimesNewRomanPSMT"),
        FontHint(family: "Georgia", name: "Georgia"),
        FontHint(family: "Verdana", name: "Verdana"),
        FontHint(family: "Trebuchet MS", name: "TrebuchetMS"),
        FontHint(family: "Courier New", name: "CourierNewPSMT"),
        FontHint(family: "Comic Sans MS", name: "ComicSansMS"),
    ]

    /// The faces to fit, in order: the host's named face alone, else the face that fitted last
    /// time, Arial, then the fallbacks.
    static func faces(hint: FontHint?, preferred: FontHint?) -> [FontHint] {
        if let hint, hint.name != nil || hint.family != nil { return [hint] }
        var out: [FontHint] = []
        for face in [preferred].compactMap({ $0 }) + [defaultFace] + fallbackFaces
        where !out.contains(where: { $0.name == face.name }) {
            out.append(face)
        }
        return out
    }

    /// - Parameters:
    ///   - windowFrame: the host window, AppKit global coordinates.
    ///   - paragraph: the paragraph's text before the caret (`DocsCanvas.paragraphBefore`).
    ///   - font: the host's reported font, if any (size in Docs' CSS points, before zoom).
    ///   - preferredFace: the face the last anchor in this document fitted (`DocsLineAnchor.face`).
    ///   - after: the paragraph's text after the caret (`DocsCanvas.paragraphAfter`), empty at its end.
    ///   - document: the box's whole text (before and after the caret): tells lines that wrapped,
    ///     which show where the text column ends, from lines that end their paragraph.
    ///   - near: where the line was found last time (`DocsLineAnchor.screenLine`): only a band of the
    ///     window around it is read first, the whole window only if the band misses.
    public func locate(pid: pid_t, windowFrame: CGRect, paragraph: String, after: String = "", document: String = "",
                       font hint: FontHint?, preferredFace: FontHint? = nil, near: CGRect? = nil, ownPid: pid_t) async -> DocsLineAnchor? {
        guard CGPreflightScreenCaptureAccess(), !IsSecureEventInputEnabled(),
              windowFrame.width > 100, windowFrame.height > 100 else { return nil }
        let started = ContinuousClock.now
        guard let captured = await TypedTextLocator.captureDisplay(
            strip: windowFrame, anchor: CGPoint(x: windowFrame.midX, y: windowFrame.midY), pid: pid, ownPid: ownPid)
        else { return nil }
        var result = LookResult(note: "no band")
        if let near, let band = Self.band(captured, around: near) {
            result = await Self.anchor(in: band, paragraph: paragraph, after: after, document: document, font: hint,
                                       preferredFace: preferredFace)
            result.note = "band " + result.note
        }
        if result.anchor == nil {
            result = await Self.anchor(in: captured, paragraph: paragraph, after: after, document: document, font: hint,
                                       preferredFace: preferredFace)
        }
        DrawDebugLog.note("docs locate: \(result.note) time=\(ContinuousClock.now - started)")
        return result.anchor
    }

    /// The alignment two looks at the same line show (`DocsLineAnchor.inferAlignment`), measured
    /// in the face and size the current look fitted.
    public static func alignment(previous: DocsLineAnchor, current: DocsLineAnchor) -> DocsLineAnchor.Alignment? {
        let face = current.face ?? defaultFace
        let font = TextCalibrationProbe.font(for: face, size: current.pointSize)
        return DocsLineAnchor.inferAlignment(previous: previous, current: current,
                                             measure: { CGFloat(TemplateMatch.lineWidth($0, font: font)) })
    }

    /// Rows of the window this many line heights above and below the last line: enough for the
    /// caret's next line after a wrap and for a few lines of drift, a tenth of a tall window.
    static let bandLines: CGFloat = 6

    /// A copy of `captured` cut to a band of full width around `line` (global top-left points), or
    /// nil when the band would be most of the capture anyway.
    static func band(_ captured: TextCalibrationProbe.CapturedStrip, around line: CGRect) -> TextCalibrationProbe.CapturedStrip? {
        let margin = max(line.height, 8) * bandLines
        let wanted = CGRect(x: captured.inside.minX, y: line.minY - margin, width: captured.inside.width,
                            height: line.height + margin * 2).intersection(captured.inside)
        guard !wanted.isNull, wanted.height >= 24, wanted.height < captured.inside.height * 0.6 else { return nil }
        let px = captured.pixelsPerPoint
        let top = Int(((wanted.minY - captured.inside.minY) * px).rounded(.down))
        let rows = min(captured.gray.height - top, Int((wanted.height * px).rounded(.up)))
        guard top >= 0, rows > 8,
              let image = captured.image.cropping(to: CGRect(x: 0, y: top, width: captured.image.width, height: rows))
        else { return nil }
        let w = captured.gray.width
        let bytes = Array(captured.gray.bytes[(top * w)..<((top + rows) * w)])
        let inside = CGRect(x: captured.inside.minX, y: captured.inside.minY + CGFloat(top) / px,
                            width: captured.inside.width, height: CGFloat(rows) / px)
        return TextCalibrationProbe.CapturedStrip(image: image, gray: (bytes, w, rows), inside: inside,
                                                  pixelsPerPoint: px, primaryHeight: captured.primaryHeight)
    }

    /// Sizes close together around what an OCR line this tall holds, for large text (Slides titles,
    /// zoomed Docs): above `TemplateMatch.locateSizes`' range, the zoom steps around the reported size
    /// are 7 % apart and `locate`'s coarse pass takes every other one, so the right size was skipped
    /// (2026-12-02: a 52 pt title at 80 % fit at 55.4, tried 52 and 58.9). Vision's box for a line is
    /// about the font size tall (0.9-1.1 of it with or without descenders).
    static func sizesAroundLine(height: CGFloat) -> [CGFloat] {
        guard height > 24 else { return [] }
        var out: [CGFloat] = [], s = height * 0.85
        while s <= height * 1.2 { out.append((s * 4).rounded() / 4); s *= 1.02 }
        return out
    }

    /// Why a look found no line, for draw.log.
    struct LookResult {
        var anchor: DocsLineAnchor?
        var note: String
    }

    /// Finds the caret's line in a captured window (split out so tests can feed rendered pages).
    static func anchor(in captured: TextCalibrationProbe.CapturedStrip, paragraph: String, after: String = "",
                       document: String = "", font hint: FontHint?, preferredFace: FontHint? = nil) async -> LookResult {
        guard let read = await ScreenContextProvider.recognize(captured.image, band: captured.inside) else {
            return LookResult(note: "ocr failed")
        }
        let lines = DocsCanvas.linesTallEnough(read, reportedSize: hint?.pointSize)
        guard let match = DocsCanvas.caretLine(paragraphBefore: paragraph, paragraphAfter: after,
                                               lines: lines.map { ($0.text, $0.rect) }) else {
            return LookResult(note: "no line matched (\(lines.count) lines)")
        }
        let px = captured.pixelsPerPoint
        let gray = captured.gray
        // A band around OCR's line: its height again above and below, two ems either side.
        let lineH = match.rect.height
        let x0 = max(0, Int(((match.rect.minX - lineH * 2) - captured.inside.minX) * px))
        let x1 = min(gray.width, Int(((match.rect.maxX + lineH * 3) - captured.inside.minX) * px))
        let y0 = max(0, Int(((match.rect.minY - lineH) - captured.inside.minY) * px))
        let y1 = min(gray.height, Int(((match.rect.maxY + lineH) - captured.inside.minY) * px))
        guard x1 - x0 > 16, y1 - y0 > 8 else { return LookResult(note: "band too small") }
        let cropW = x1 - x0, cropH = y1 - y0
        var crop = [UInt8](repeating: 0, count: cropW * cropH)
        for row in 0..<cropH {
            let src = (y0 + row) * gray.width + x0
            crop.replaceSubrange(row * cropW..<(row + 1) * cropW, with: gray.bytes[src..<src + cropW])
        }
        // Sizes: the reported size itself (Docs' 11 pt is 14.66667, between quarter points), around
        // it at any zoom from 50% to 200%, and what fits the line.
        var sizes = Set(TemplateMatch.locateSizes(fieldHeight: lineH * 1.6))
        if let reported = hint?.pointSize, reported > 0 {
            sizes.insert(reported)
            for zoom in stride(from: 0.5, through: 2.0, by: 0.05) { sizes.insert((reported * zoom * 4).rounded() / 4) }
        }
        sizes.formUnion(Self.sizesAroundLine(height: lineH))
        let candidates = sizes.filter { $0 >= 6 && $0 <= lineH * 1.6 }.sorted()
        guard !candidates.isEmpty else { return LookResult(note: "no sizes") }
        var face = Self.defaultFace
        var fitted: TextLocation?
        var note = "no fit (ocr=\(String(format: "%.2f", match.similarity)))"
        for option in Self.faces(hint: hint, preferred: preferredFace) {
            var candidateFace = option
            candidateFace.pointSize = hint?.pointSize
            // The whole line is drawn, text after the caret included: nothing may follow its end.
            guard let found = TemplateMatch.locate(gray: crop, width: cropW, height: cropH, scale: px, text: match.text,
                                                   sizes: candidates,
                                                   font: { TextCalibrationProbe.font(for: candidateFace, size: $0) },
                                                   finePass: true) else { continue }
            note = String(format: "ocr=%.2f size=%.2f score=%.3f trailing=%.2f chars=%d",
                          match.similarity, found.pointSize, found.score, found.trailingInk, match.text.count)
                + (match.after.isEmpty ? "" : " after=\(match.after.count)") + " face=\(option.family ?? option.name ?? "?")"
            if found.isConfident { face = candidateFace; fitted = found; break }
        }
        guard let found = fitted else { return LookResult(note: note + " not confident") }
        // Crop pixels -> AppKit global points.
        let startX = captured.inside.minX + (CGFloat(x0) + CGFloat(found.startColumn)) / px
        let baselineCG = captured.inside.minY + (CGFloat(y0) + CGFloat(found.baselineRow)) / px
        // Past two ems inside the capture's right edge the line can't be checked: stop there, or
        // sooner at the text column's edge when the other lines show it (a line that wraps while
        // typing then lets go instead of running on past the margin).
        let lineFont = TextCalibrationProbe.font(for: face, size: found.pointSize)
        let column = DocsCanvas.columnRight(
            line: match.rect, lineText: match.text, wrapped: match.before.count < paragraph.count, startX: startX,
            em: found.pointSize, lines: lines.map { ($0.text, $0.rect) }, document: document,
            measure: { CGFloat(TemplateMatch.lineWidth($0, font: lineFont)) })
        let rightLimit = min(captured.inside.maxX - found.pointSize * 2, column ?? .infinity)
        var anchor = DocsLineAnchor(startX: startX, baseline: captured.primaryHeight - baselineCG,
                                    pointSize: found.pointSize, rightLimit: rightLimit, paragraph: paragraph,
                                    lineText: match.before)
        anchor.face = FontHint(family: face.family, name: face.name)
        anchor.screenLine = match.rect
        note += column.map { String(format: " column=%.0f", $0) } ?? " column=?"
        return LookResult(anchor: anchor, note: note)
    }
}
