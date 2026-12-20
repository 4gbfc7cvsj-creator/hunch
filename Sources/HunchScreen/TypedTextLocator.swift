import AppKit
import Carbon.HIToolbox
import CoreGraphics
import HunchCore
import ScreenCaptureKit

/// Finds the caret on screen for fields that report no text positions (the new Discord's message
/// box, Chrome's address bar, which answers every range with an empty rect and reports no font):
/// captures a band around the field's frame (hosts misreport it: Chrome's address bar frame sat
/// ~330 pt left of the real one), reads the caret off the pixels in memory (`InkCaret`), and keeps a
/// few numbers (`TypedCaretLook`).
/// Requires Screen Recording permission; does nothing without it or during Secure Input.
public final class TypedTextLocator: Sendable {
    public init() {}

    /// - Parameters:
    ///   - fieldFrame: the field, AppKit global coordinates.
    ///   - before: the field's whole text before the caret (the caret ends it).
    ///   - font: the host's reported font, if any.
    ///   - known: where this app's line was seen to start before (`TypedAnchorBook`): its size
    ///     narrows the sizes tried, and a line starting at the field's left edge says the frame is
    ///     where the host draws, so its right edge is where lines wrap.
    public func locate(pid: pid_t, fieldFrame field: CGRect, before: String, font hint: FontHint?,
                       known: TypedTextAnchor?, ownPid: pid_t) async -> TypedCaretLook? {
        guard CGPreflightScreenCaptureAccess(), !IsSecureEventInputEnabled(),
              TypedTextAnchor.isEligible(before: before),
              field.width >= TextCalibrationProbe.minStripWidth, field.height > 6,
              [field.minX, field.minY, field.maxX, field.maxY].allSatisfy({ $0.isFinite && abs($0) < 1e6 }) else {
            DrawDebugLog.note("locate skipped: access=\(CGPreflightScreenCaptureAccess()) field=\(DrawDebugLog.fmt(field))")
            return nil
        }
        let band = TypedTextAnchor.searchBand(fieldFrame: field)
        guard let captured = await Self.captureDisplay(strip: band, anchor: CGPoint(x: field.midX, y: band.midY),
                                                       pid: pid, ownPid: ownPid)
        else { return nil }
        let px = captured.pixelsPerPoint
        let sizes: [CGFloat]
        if let reported = hint?.pointSize {
            sizes = TemplateMatch.candidateSizes(reported: reported, caretHeight: reported)
        } else if let size = known?.pointSize, size > 1, size <= TemplateMatch.maximumPointSize {
            sizes = stride(from: size - 1, through: size + 1, by: 0.25).map { $0 }
        } else {
            sizes = TemplateMatch.locateSizes(fieldHeight: min(field.height, 40))
        }
        // The field's rows in the capture: a match there beats one outside it.
        let fieldTop = (captured.primaryHeight - field.maxY - captured.inside.minY) * px
        let fieldBottom = (captured.primaryHeight - field.minY - captured.inside.minY) * px
        let rows = Double(max(0, fieldTop))...Double(max(0, fieldBottom))
        let started = ContinuousClock.now
        let found = InkCaret.find(gray: captured.gray.bytes, width: captured.gray.width, height: captured.gray.height,
                                  scale: px, before: before, sizes: sizes,
                                  font: { TextCalibrationProbe.font(for: hint, size: $0) }, preferRows: rows,
                                  fieldColumns: Int(max(0, (field.minX - captured.inside.minX) * px))...Int(max(0, (field.maxX - captured.inside.minX) * px)))
        if DrawDebugLog.isEnabled {
            let url = DrawDebugLog.logDirectory.appendingPathComponent("locate-strip.png")
            if let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, captured.image, nil)
                CGImageDestinationFinalize(dest)
            }
            DrawDebugLog.note("locate field=\(DrawDebugLog.fmt(field)) px=\(captured.gray.width)x\(captured.gray.height) "
                + "found=\(found.map { String(format: "size=%.2f caret=%.1f baselineRow=%.2f score=%.3f hostCaret=%@ start=%@", $0.pointSize, $0.caretColumn, $0.baselineRow, $0.score, $0.hostCaret ? "yes" : "no", $0.lineStartColumn.map { String(format: "%.1f", $0) } ?? "nil") } ?? "nil") "
                + "time=\(ContinuousClock.now - started)")
        }
        guard let found else { return nil }
        // Capture pixels -> AppKit global points.
        let caretX = captured.inside.minX + CGFloat(found.caretColumn) / px
        let baseline = captured.primaryHeight - (captured.inside.minY + CGFloat(found.baselineRow) / px)
        let lineStart = found.lineStartColumn.map { captured.inside.minX + CGFloat($0) / px - field.minX }
        // Where lines end. A frame whose left edge is where the host's text starts is where it draws,
        // and its right edge is where lines wrap (the new Discord). Otherwise (Chrome's misplaced
        // frame) the caret is placed while it stays two ems inside the captured band: text running
        // past it is scrolled or cut off by the host.
        let startOffset = lineStart ?? known?.startOffset
        let frameIsTrue = startOffset.map { $0 >= -4 && $0 <= Self.maximumTextInset } ?? false
        let limit = frameIsTrue ? -2 : captured.inside.maxX - found.pointSize * 2 - field.maxX
        let look = TypedCaretLook(
            caretOffset: caretX - field.minX, baselineOffset: baseline - field.minY, pointSize: found.pointSize,
            rightLimitMargin: limit, hostCaret: found.hostCaret,
            lineStart: lineStart.map {
                TypedTextAnchor(startOffset: $0, baselineOffset: baseline - field.minY, pointSize: found.pointSize,
                                rightLimitMargin: limit)
            })
        DrawDebugLog.note(String(format: "locate caret=%.1f baseline=%.1f limit=%.1f (field-relative)%@",
                                 look.caretOffset, look.baselineOffset, field.width + limit,
                                 lineStart.map { String(format: " lineStart=%.1f", $0) } ?? ""))
        return look
    }

    /// Farthest a field's text may start from its left edge (padding) for the frame to count as
    /// where the host draws.
    static let maximumTextInset: CGFloat = 40

    /// Captures `strip` (AppKit global) as it shows on the display holding `anchor`, without
    /// Hunch's own windows. Not one window: Chrome redraws the address bar in its dropdown,
    /// a separate window, and a capture of that window came back offset by the window's origin.
    /// Nil unless the host is the frontmost app on that spot.
    static func captureDisplay(strip: CGRect, anchor: CGPoint, pid: pid_t,
                               ownPid: pid_t) async -> TextCalibrationProbe.CapturedStrip? {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let stripCG = CGRect(x: strip.minX, y: primaryHeight - strip.maxY, width: strip.width, height: strip.height)
        let anchorCG = CGPoint(x: anchor.x, y: primaryHeight - anchor.y)
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        else { DrawDebugLog.note("locate skipped: no shareable content"); return nil }
        // The window on top at the field must be the host's (or ours): anything else covers the field.
        let infos = content.windows.map {
            WindowInfo(id: $0.windowID, pid: $0.owningApplication?.processID ?? -1, frame: $0.frame,
                       layer: $0.windowLayer, isOnScreen: $0.isOnScreen)
        }
        let top = WindowSelection.frontToBack(infos, order: WindowSelection.stackingOrder()).first {
            $0.pid != ownPid && $0.layer == 0 && $0.isOnScreen && $0.frame.contains(anchorCG)
        }
        guard top?.pid == pid,
              let display = content.displays.first(where: { $0.frame.contains(anchorCG) })
        else { DrawDebugLog.note("locate skipped: no host window or display at the field"); return nil }
        let inside = stripCG.intersection(display.frame)
        guard !inside.isNull, inside.height >= 8, inside.width >= TextCalibrationProbe.minStripWidth else {
            DrawDebugLog.note("locate skipped: band off the display")
            return nil
        }

        let own = content.applications.filter { $0.processID == ownPid }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: inside.minX - display.frame.minX, y: inside.minY - display.frame.minY,
                                   width: inside.width, height: inside.height)
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(1, Int(inside.width * scale))
        config.height = max(1, Int(inside.height * scale))
        config.showsCursor = false
        config.capturesAudio = false
        guard !IsSecureEventInputEnabled(),
              let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
              let gray = TextCalibrationProbe.grayscale(image)
        else { DrawDebugLog.note("locate skipped: capture failed"); return nil }
        return TextCalibrationProbe.CapturedStrip(image: image, gray: gray, inside: inside,
                                                  pixelsPerPoint: CGFloat(gray.height) / inside.height,
                                                  primaryHeight: primaryHeight)
    }
}
