import AppKit
import HunchCore

private final class GridPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A tile that takes a click without making Hunch active: the app being typed in stays in front.
private final class TileView: NSView {
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    /// The image inside must not swallow the click.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// What the GIF grid shows under the caret.
public enum GIFGridState: Equatable {
    /// The first search ever: what leaves the Mac, Tab to allow, Esc for not now.
    case consent(query: String)
    case loading(query: String)
    /// One page: up to eight tiles (`images[i]` nil while that preview loads), the highlighted one on
    /// this page, and whether pages lie above (Up from the top row) or below (Down from the bottom row).
    case results(query: String, titles: [String], images: [NSImage?], selected: Int, above: Bool = false,
                 below: Bool = false)
    case empty(query: String)
    case message(String)
    /// A word list (`/syn happy`): one page of up to 16 words, 4 × 4; `footer` names the lookup.
    case words(footer: String, words: [String], selected: Int, above: Bool = false, below: Bool = false)
    /// The word list's other states (first-use question, loading, nothing found, an error): a
    /// centered title and detail, the footer, and the keys hint (Tab Allow… on the question).
    case wordsNote(footer: String, title: String, detail: String?, hint: String = "")
}

/// The GIF search grid (2 × 4) under the caret. Like the pick list it never takes focus or clicks:
/// the arrows move, Tab inserts, Esc closes, routed through the accept tap.
@MainActor
public final class GIFGridPanel {
    public static let columns = 4
    /// Rows on one page; Down from the last turns to the next page.
    public static let rows = 2
    /// Rows of a word list's page (the same panel, smaller tiles).
    public static let wordRows = 4
    static let tile = CGSize(width: 96, height: 72)
    static let gap: CGFloat = 6
    static let inset: CGFloat = 8
    static let footerHeight: CGFloat = 22

    private var panel: GridPanel?
    private var shownState: GIFGridState?
    /// A tile was clicked (its index): insert that GIF.
    public var onPick: ((Int) -> Void)?

    public init() {}

    public var isShowing: Bool { panel?.isVisible == true }

    public func show(_ state: GIFGridState, topLeft: CGPoint, caretTop: CGFloat) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if state != shownState || !panel.isVisible {
            panel.contentView = makeContent(state)
            shownState = state
        }
        // The grid's own size, never the window's: a content view takes the window's frame, and a
        // rounded frame read back that way grew a pixel per redraw (the top margin crept up).
        let size = Self.size
        var origin = CGPoint(x: topLeft.x, y: topLeft.y - size.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(topLeft) }) ?? NSScreen.main {
            let visible = screen.visibleFrame.insetBy(dx: 4, dy: 4)
            if origin.y < visible.minY { origin.y = caretTop + 4 }
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        }
        origin = CGPoint(x: origin.x.rounded(), y: origin.y.rounded())
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }

    var frameForTesting: CGRect { panel?.frame ?? .zero }

    public func hide() {
        panel?.orderOut(nil)
        shownState = nil
    }

    static var width: CGFloat { CGFloat(columns) * tile.width + CGFloat(columns - 1) * gap + inset * 2 }
    static var gridHeight: CGFloat { CGFloat(rows) * tile.height + CGFloat(rows - 1) * gap }
    static var size: CGSize { CGSize(width: width, height: inset * 2 + gridHeight + footerHeight) }

    /// The grid's content (also for offscreen renders).
    public func makeContent(_ state: GIFGridState) -> NSView {
        let width = Self.size.width
        let height = Self.size.height
        let background = NSVisualEffectView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        background.setAccessibilityRole(.group)
        switch state {
        case .words, .wordsNote: background.setAccessibilityLabel("Hunch word list")
        default: background.setAccessibilityLabel("Hunch GIF search")
        }

        let gridFrame = CGRect(x: Self.inset, y: Self.inset + Self.footerHeight, width: width - Self.inset * 2,
                               height: Self.gridHeight)
        let footer: String
        switch state {
        case .consent(let query):
            background.addSubview(centered(
                "Search KLIPY for “\(query)”?",
                detail: "GIF search sends what you type after /gif, and your IP address, to KLIPY. "
                    + "Nothing else from the text box is sent.",
                in: gridFrame))
            footer = "Tab  Allow     Esc  Not now"
        case .loading(let query):
            addTiles(to: background, in: gridFrame, images: Array(repeating: nil, count: 8), titles: [], selected: nil)
            footer = "Search KLIPY: \(query)…"
        case .results(let query, let titles, let images, let selected, let above, let below):
            addTiles(to: background, in: gridFrame, images: images, titles: titles, selected: selected)
            let more = (above ? " ▲" : "") + (below ? " ▼" : "")
            footer = "Search KLIPY: \(query)" + (more.isEmpty ? "" : "  " + more)
        case .empty(let query):
            background.addSubview(centered("No GIFs for “\(query)”", detail: "Try other words.", in: gridFrame))
            footer = "Search KLIPY"
        case .message(let text):
            background.addSubview(centered(text, detail: nil, in: gridFrame))
            footer = "Search KLIPY"
        case .words(let text, let words, let selected, let above, let below):
            addWords(to: background, in: gridFrame, words: words, selected: selected)
            let more = (above ? " ▲" : "") + (below ? " ▼" : "")
            footer = text + (more.isEmpty ? "" : "  " + more)
        case .wordsNote(let text, let title, let detail, _):
            background.addSubview(centered(title, detail: detail, in: gridFrame))
            footer = text
        }
        let hint: String = {
            switch state {
            case .results, .words: return "Arrows  Return or click inserts  Esc"
            case .wordsNote(_, _, _, let hint): return hint
            default: return ""
            }
        }()
        background.addSubview(footerView(footer, hint: hint, width: width))
        return background
    }

    private func addTiles(to view: NSView, in frame: CGRect, images: [NSImage?], titles: [String], selected: Int?) {
        for index in 0..<min(images.count, Self.columns * Self.rows) {
            let row = index / Self.columns, column = index % Self.columns
            let x = frame.minX + CGFloat(column) * (Self.tile.width + Self.gap)
            let y = frame.maxY - CGFloat(row + 1) * Self.tile.height - CGFloat(row) * Self.gap
            let tileFrame = CGRect(x: x, y: y, width: Self.tile.width, height: Self.tile.height)
            let holder = TileView(frame: tileFrame)
            if !titles.isEmpty { holder.onClick = { [weak self] in self?.onPick?(index) } }
            holder.wantsLayer = true
            holder.layer?.cornerRadius = 6
            holder.layer?.masksToBounds = true
            holder.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            if let image = images[index] {
                let imageView = NSImageView(frame: holder.bounds)
                imageView.image = image
                imageView.imageScaling = .scaleProportionallyUpOrDown
                imageView.animates = true
                imageView.autoresizingMask = [.width, .height]
                holder.addSubview(imageView)
            }
            holder.setAccessibilityRole(.image)
            holder.setAccessibilityLabel(titles.indices.contains(index) ? titles[index] : "GIF")
            view.addSubview(holder)
            if index == selected {
                let ring = NSView(frame: tileFrame.insetBy(dx: -2.5, dy: -2.5))
                ring.wantsLayer = true
                ring.layer?.borderColor = NSColor.controlAccentColor.cgColor
                ring.layer?.borderWidth = 3
                ring.layer?.cornerRadius = 8
                holder.setAccessibilitySelected(true)
                view.addSubview(ring)
            }
        }
    }

    /// Words as chips, 4 × 4, the highlighted one ringed.
    private func addWords(to view: NSView, in frame: CGRect, words: [String], selected: Int) {
        let rows = Self.wordRows
        let height = (frame.height - CGFloat(rows - 1) * Self.gap) / CGFloat(rows)
        for index in 0..<min(words.count, Self.columns * rows) {
            let row = index / Self.columns, column = index % Self.columns
            let x = frame.minX + CGFloat(column) * (Self.tile.width + Self.gap)
            let y = frame.maxY - CGFloat(row + 1) * height - CGFloat(row) * Self.gap
            let chipFrame = CGRect(x: x, y: y, width: Self.tile.width, height: height)
            let chip = TileView(frame: chipFrame)
            chip.onClick = { [weak self] in self?.onPick?(index) }
            chip.wantsLayer = true
            chip.layer?.cornerRadius = 6
            chip.layer?.backgroundColor = (index == selected ? NSColor.controlAccentColor.withAlphaComponent(0.18)
                                           : NSColor.quaternaryLabelColor).cgColor
            let label = NSTextField(labelWithString: words[index])
            label.font = .systemFont(ofSize: 12.5, weight: index == selected ? .semibold : .regular)
            label.alignment = .center
            label.lineBreakMode = .byTruncatingTail
            let labelHeight = ceil(label.fittingSize.height)
            label.frame = CGRect(x: 4, y: (height - labelHeight) / 2, width: Self.tile.width - 8, height: labelHeight)
            chip.addSubview(label)
            chip.setAccessibilityRole(.button)
            chip.setAccessibilityLabel(words[index])
            view.addSubview(chip)
            if index == selected {
                let ring = NSView(frame: chipFrame.insetBy(dx: -2, dy: -2))
                ring.wantsLayer = true
                ring.layer?.borderColor = NSColor.controlAccentColor.cgColor
                ring.layer?.borderWidth = 2
                ring.layer?.cornerRadius = 7
                chip.setAccessibilitySelected(true)
                view.addSubview(ring)
            }
        }
    }

    private func centered(_ title: String, detail: String?, in frame: CGRect) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        let titleLabel = NSTextField(wrappingLabelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.preferredMaxLayoutWidth = frame.width - 24
        stack.addArrangedSubview(titleLabel)
        if let detail {
            let detailLabel = NSTextField(wrappingLabelWithString: detail)
            detailLabel.font = .systemFont(ofSize: 11.5)
            detailLabel.textColor = .secondaryLabelColor
            detailLabel.alignment = .center
            detailLabel.preferredMaxLayoutWidth = frame.width - 24
            stack.addArrangedSubview(detailLabel)
        }
        let size = stack.fittingSize
        stack.frame = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                             width: size.width, height: size.height)
        return stack
    }

    private func footerView(_ text: String, hint: String, width: CGFloat) -> NSView {
        let view = NSView(frame: CGRect(x: Self.inset, y: Self.inset - 2, width: width - Self.inset * 2,
                                        height: Self.footerHeight))
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        let hintLabel = NSTextField(labelWithString: hint)
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .right
        let hintWidth = ceil(hintLabel.fittingSize.width)
        hintLabel.frame = CGRect(x: view.frame.width - hintWidth, y: 2, width: hintWidth, height: 16)
        label.frame = CGRect(x: 2, y: 2, width: view.frame.width - hintWidth - 10, height: 16)
        view.addSubview(label)
        view.addSubview(hintLabel)
        return view
    }

    private func makePanel() -> GridPanel {
        let p = GridPanel(contentRect: CGRect(x: 0, y: 0, width: Self.width, height: 200),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = false   // a click on a GIF inserts it
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return p
    }
}
