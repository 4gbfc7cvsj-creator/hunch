import AppKit
import HunchCore

private final class PickPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The pick list under the caret for `:` emoji search and `/` macro names: one row per match
/// (emoji or trigger + name, then what it is), the highlighted row in the accent color. Never takes
/// focus or clicks; the keys are Up/Down (move), Tab (take), Esc (close), routed through the
/// accept tap. The highlighted row is also the ghost at the caret.
@MainActor
public final class PickListPanel {
    private var panel: PickPanel?

    /// Widest the list gets; it shrinks to its longest row (emoji rows are short).
    public static let width: CGFloat = 300
    static let minWidth: CGFloat = 140
    static let rowHeight: CGFloat = 26

    public init() {}

    public var isShowing: Bool { panel?.isVisible == true }

    /// Shows the rows with the top-left at `topLeft` (AppKit global), flipped above the caret when
    /// there's no room below (`caretTop`: the caret's top edge).
    public func show(rows: [PickRow], selected: Int, topLeft: CGPoint, caretTop: CGFloat) {
        guard !rows.isEmpty else { hide(); return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let content = makeContent(rows: rows, selected: selected)
        // Before it goes in: a content view takes the window's size, and read back that way the list
        // stayed as tall as the first window, its top rows cut off.
        let size = content.frame.size
        panel.contentView = content
        var origin = CGPoint(x: topLeft.x, y: topLeft.y - size.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(topLeft) }) ?? NSScreen.main {
            let visible = screen.visibleFrame.insetBy(dx: 4, dy: 4)
            if origin.y < visible.minY { origin.y = caretTop + 4 }
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        }
        panel.setFrame(CGRect(origin: origin, size: size).integral, display: true)
        panel.orderFrontRegardless()
    }

    public func hide() { panel?.orderOut(nil) }

    var frameForTesting: CGRect { panel?.frame ?? .zero }

    /// The list's content (also for offscreen renders).
    public func makeContent(rows: [PickRow], selected: Int) -> NSView {
        let inset: CGFloat = 4
        let height = CGFloat(rows.count) * Self.rowHeight + inset * 2
        let labels = rows.enumerated().map { label(for: $0.element, highlighted: $0.offset == selected) }
        let widest = labels.map { ceil($0.fittingSize.width) }.max() ?? 0
        let width = min(Self.width, max(Self.minWidth, widest + 16 + inset * 2))
        let background = NSVisualEffectView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 8
        background.layer?.masksToBounds = true
        for (index, row) in rows.enumerated() {
            let y = height - inset - CGFloat(index + 1) * Self.rowHeight
            let frame = CGRect(x: inset, y: y, width: width - inset * 2, height: Self.rowHeight)
            background.addSubview(rowView(row, label: labels[index], highlighted: index == selected, frame: frame))
        }
        background.setAccessibilityRole(.list)
        background.setAccessibilityLabel("Hunch matches")
        return background
    }

    private func rowView(_ row: PickRow, label: NSTextField, highlighted: Bool, frame: CGRect) -> NSView {
        let view = NSView(frame: frame)
        view.wantsLayer = true
        if highlighted {
            view.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            view.layer?.cornerRadius = 5
        }
        label.frame = CGRect(x: 8, y: (frame.height - 18) / 2, width: frame.width - 16, height: 18)
        view.addSubview(label)
        view.setAccessibilityRole(.row)
        view.setAccessibilityLabel([row.icon, row.title, row.detail].compactMap { $0 }.joined(separator: " "))
        view.setAccessibilitySelected(highlighted)
        return view
    }

    private func label(for row: PickRow, highlighted: Bool) -> NSTextField {
        let text = NSMutableAttributedString()
        let primary: NSColor = highlighted ? .alternateSelectedControlTextColor : .labelColor
        let secondary: NSColor = highlighted ? .alternateSelectedControlTextColor.withAlphaComponent(0.8) : .secondaryLabelColor
        if let icon = row.icon {
            text.append(NSAttributedString(string: icon + "  ", attributes: [.font: NSFont.systemFont(ofSize: 15)]))
        }
        text.append(NSAttributedString(string: row.title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: primary]))
        if !row.detail.isEmpty {
            text.append(NSAttributedString(string: "  " + row.detail, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: secondary]))
        }
        let label = NSTextField(labelWithAttributedString: text)
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    private func makePanel() -> PickPanel {
        let p = PickPanel(contentRect: CGRect(x: 0, y: 0, width: Self.width, height: 100),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return p
    }
}
