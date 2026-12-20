import AppKit
import HunchCore

/// Dictation's live words once they no longer fit on the caret's line: the field's text before the
/// caret, then what has been heard so far, in a box of Hunch's own laid right over the text box (the
/// field itself is left alone until the cleaned text goes in, in one paste). It looks like the field:
/// opaque, in the field's background, font and text color where the host reports them; Whisper's text
/// lighter, the rough words after it lighter still. It covers the text box's width and grows upward from
/// the box's bottom edge with the dictation; only text taller than the screen has room for loses its
/// first lines. An outline marks its edge, since the field under it doesn't grow with it. It never
/// takes focus and lets clicks through.
@MainActor
public final class LiveWordsBubble {
    private let panel: NSPanel
    private let background = NSView()
    private let label = LiveWordsTextView()
    /// Holds `label` (same frame); the cleaning-up sweep masks it (not flipped, so the mask's
    /// coordinates are the layer's own).
    private let pulseHost = NSView()
    /// Bumped by each show and hide, so a fade that finishes after them leaves the box alone.
    private var generation = 0
    public private(set) var isFading = false

    /// Width with no text box to match (next to the caret).
    nonisolated static let caretWidth: CGFloat = 520
    nonisolated static let minWidth: CGFloat = 220
    nonisolated static let gap: CGFloat = 6
    nonisolated static let inset: CGFloat = 10
    static let font = NSFont.systemFont(ofSize: 13)
    nonisolated static let cornerRadius: CGFloat = 6

    public init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 40),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hasShadow = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.setAccessibilityLabel("Dictation")

        background.wantsLayer = true
        background.layer?.cornerRadius = Self.cornerRadius
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 1

        pulseHost.wantsLayer = true
        pulseHost.addSubview(label)
        background.addSubview(pulseHost)
        panel.contentView = background
    }

    public var isVisible: Bool { panel.isVisible }

    /// Shows `typed` (the field's text before the caret), then `heard` (Whisper's text), then `rough`
    /// (the recognizer's words not yet replaced) over `geometry`'s text box (AppKit screen coordinates),
    /// next to the caret when the box isn't known. No dictation to show hides it.
    public func show(typed: String, heard: String, rough: String, geometry: CaretGeometry) {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let rough = rough.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty || !rough.isEmpty else { return hide() }
        let anchor = geometry.fieldFrame ?? geometry.caretRect
        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 10_000, height: 10_000)
        let width = Self.width(box: geometry.fieldFrame, visible: visible)
        let textWidth = width - 2 * Self.inset
        let room = Self.textRoom(box: geometry.fieldFrame, caret: geometry.caretRect, visible: visible)
        let font = Self.hostFont(geometry.font, caretHeight: geometry.caretRect.height)
        let typedColor = geometry.font?.textColor.map(Self.color) ?? .labelColor
        background.layer?.backgroundColor = (geometry.font?.backgroundColor.map(Self.color)
            ?? NSColor.textBackgroundColor).withAlphaComponent(1).cgColor
        background.layer?.borderColor = Self.outline(typed: typedColor).cgColor
        let text = Self.lastLines(typed: typed, heard: heard, rough: rough, width: textWidth, maxHeight: room,
                                  font: font, colors: Self.colors(typed: typedColor))
        endFade()
        SweepMask.remove(from: pulseHost)
        label.text = text
        label.needsDisplay = true
        let height = ceil(text.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        let size = Self.size(width: width, textHeight: height, box: geometry.fieldFrame, visible: visible)
        // Text from the top, like the field's own.
        pulseHost.frame = CGRect(x: Self.inset, y: size.height - (Self.inset - 1) - height, width: textWidth, height: height)
        label.frame = pulseHost.bounds
        panel.setFrame(Self.placement(size: size, box: geometry.fieldFrame, caret: geometry.caretRect,
                                      visible: visible), display: true)
        panel.orderFrontRegardless()
    }

    public func hide() {
        endFade()
        panel.orderOut(nil)
        SweepMask.remove(from: pulseHost)
    }

    /// While the dictation is transcribed and cleaned up: the text stays put, dimmed, with a soft
    /// band sweeping through it line by line (`ProcessingSweep`); with `reduceMotion`, a steady dim.
    /// Lasts until the box is shown again or hidden.
    public func pulse(reduceMotion: Bool) {
        guard panel.isVisible else { return }
        let height = pulseHost.bounds.height
        // The lines as the label draws them (top-down), in the host's bottom-up coordinates.
        let lines = Self.lineRects(label.text, width: label.bounds.width).map {
            CGRect(x: $0.minX, y: height - $0.maxY, width: $0.width, height: $0.height)
        }
        SweepMask.apply(to: pulseHost, lines: lines, reduceMotion: reduceMotion)
    }

    /// Fades the box out over `duration`, then hides it (the cleaned text is in the field under it).
    public func fadeOut(duration: TimeInterval) {
        guard panel.isVisible, !isFading else { return }
        isFading = true
        let fading = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == fading else { return }
                self.hide()
            }
        })
    }

    private func endFade() {
        generation += 1
        isFading = false
        panel.alphaValue = 1
    }

    /// Each line's rect as `LiveWordsTextView` draws `text` at `width` wide (top-down, from the text's
    /// top-left): the used part's x and width, the full line height, in reading order.
    static func lineRects(_ text: NSAttributedString, width: CGFloat) -> [CGRect] {
        guard text.length > 0, width > 0 else { return [] }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        layout.usesFontLeading = true
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var rects: [CGRect] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, used, _, _, _ in
            rects.append(CGRect(x: used.minX, y: rect.minY, width: used.width, height: rect.height))
        }
        return rects
    }

    /// The box's size: `width` wide, as tall as the text plus insets, at least as tall as the text box it
    /// covers, at most the room from the box's bottom edge to the top of the screen.
    public nonisolated static func size(width: CGFloat, textHeight: CGFloat, box: CGRect?, visible: CGRect) -> CGSize {
        var height = textHeight + 2 * inset - 2
        if let box {
            height = max(height, box.height)
            height = min(height, max(box.height, visible.maxY - 4 - max(box.minY, visible.minY + 4)))
        }
        return CGSize(width: width, height: height)
    }

    /// The host's font at its size when it reports one, else the system font at 13 pt.
    static func hostFont(_ hint: FontHint?, caretHeight: CGFloat) -> NSFont {
        guard hint?.pointSize != nil else { return font }
        return GhostOverlayPresenter.font(for: hint, caretHeight: caretHeight)
    }

    nonisolated static func color(_ c: RGBAColor) -> NSColor {
        NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }

    /// The outline: the text color, faint (the system's separator color when the host gives none).
    static func outline(typed: NSColor) -> NSColor {
        typed == .labelColor ? .separatorColor : typed.withAlphaComponent(0.25)
    }

    /// The typed text's color, then Whisper's words and the rough words in it, progressively lighter.
    static func colors(typed: NSColor) -> [NSColor] {
        typed == .labelColor ? [.labelColor, .secondaryLabelColor, .tertiaryLabelColor]
            : [typed, typed.withAlphaComponent(0.6), typed.withAlphaComponent(0.4)]
    }

    /// The box's width: the text box's own (the box sits right over its width), else a set width next to
    /// the caret; never wider than the screen.
    public nonisolated static func width(box: CGRect?, visible: CGRect) -> CGFloat {
        let wanted = box.map { max(minWidth, $0.width) } ?? caretWidth
        return min(wanted, visible.width - 8)
    }

    /// The tallest the text can be: from the text box's bottom edge to the top of the screen; without a
    /// box, the room above the caret, or below it when there's more there (`placement` puts the box where
    /// it fits).
    public nonisolated static func textRoom(box: CGRect?, caret: CGRect, visible: CGRect) -> CGFloat {
        if let box {
            return max(0, visible.maxY - 4 - max(box.minY, visible.minY + 4) - 2 * inset + 2)
        }
        let above = visible.maxY - 4 - (caret.maxY + gap)
        let below = caret.minY - gap - (visible.minY + 4)
        return max(0, max(above, below) - 2 * inset + 2)
    }

    /// The text to draw: the words that fit `maxHeight` at `width` wide, from the end, with "…" in front
    /// when the start was cut. Words go from the front: the typed text's first, then
    /// Whisper's, then the rough words' (the last one always stays).
    static func lastLines(typed: String, heard: String, rough: String, width: CGFloat,
                          maxHeight: CGFloat = .greatestFiniteMagnitude, font: NSFont = LiveWordsBubble.font,
                          colors: [NSColor] = [.labelColor, .secondaryLabelColor, .tertiaryLabelColor]) -> NSAttributedString {
        func styled(_ parts: [[String]], cut: Bool) -> NSAttributedString {
            let out = NSMutableAttributedString()
            for (words, color) in zip(parts, colors) where !words.isEmpty {
                let lead = out.length == 0 ? (cut ? "\u{2026}" : "") : " "
                out.append(NSAttributedString(string: lead + words.joined(separator: " "),
                                              attributes: [.font: font, .foregroundColor: color]))
            }
            return out
        }
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        let limit = maxHeight == .greatestFiniteMagnitude ? maxHeight : max(lineHeight, maxHeight) + 1
        func fits(_ s: NSAttributedString) -> Bool {
            s.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                           options: [.usesLineFragmentOrigin, .usesFontLeading]).height <= limit
        }
        var parts = [typed, heard, rough].map { $0.split(separator: " ").map(String.init) }
        var full = styled(parts, cut: false)
        guard !fits(full) else { return full }
        while parts.joined().count > 1 {
            let first = parts.firstIndex { !$0.isEmpty }!
            parts[first].removeFirst()
            full = styled(parts, cut: true)
            if fits(full) { break }
        }
        return full
    }

    /// Over the text box: its left and bottom edges, growing upward. Without a box, above the caret, or
    /// below it when there's no room above. Kept on `visible`.
    public nonisolated static func placement(size: CGSize, box: CGRect?, caret: CGRect, visible: CGRect) -> CGRect {
        var origin: CGPoint
        if let box {
            origin = CGPoint(x: box.minX, y: box.minY)
        } else {
            origin = CGPoint(x: caret.minX - inset, y: caret.maxY + gap)
            if origin.y + size.height > visible.maxY - 4 { origin.y = caret.minY - gap - size.height }
        }
        origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
        origin.y = min(max(origin.y, visible.minY + 4), visible.maxY - size.height - 4)
        return CGRect(origin: origin, size: size)
    }
}

/// Draws the box's text exactly as `lastLines` measures it (`NSAttributedString.draw` with the same
/// options as `boundingRect`), so a wrapped last line is never cut off by a label that wraps a little
/// differently.
private final class LiveWordsTextView: NSView {
    var text = NSAttributedString()

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        text.draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}
