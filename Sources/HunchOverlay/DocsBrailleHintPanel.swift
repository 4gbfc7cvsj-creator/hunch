import AppKit
import HunchCore

private final class HintPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The one-time Google Docs braille hint (`DocsBrailleHint`): a small card near the top of the
/// document with the steps, a tip, and two buttons. Never takes focus from Docs, so its buttons
/// work with a click while typing stays in the document.
@MainActor
public final class DocsBrailleHintPanel: NSObject {
    private var panel: HintPanel?
    private var onOpen: (() -> Void)?
    private var onDismiss: (() -> Void)?

    public static let width: CGFloat = 340

    public var isShowing: Bool { panel?.isVisible == true }

    /// Shows the card with its top-left at `topLeft` (AppKit global), kept on screen.
    ///   - icon: the menu bar icon the user picked, shown before the title so the card is plainly Hunch's.
    public func show(topLeft: CGPoint, icon: MenuBarIconChoice = .cat, onOpen: @escaping () -> Void,
                     onDismiss: @escaping () -> Void) {
        self.onOpen = onOpen
        self.onDismiss = onDismiss
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = makeContent(icon: icon)
        let size = panel.contentView?.fittingSize ?? CGSize(width: Self.width, height: 160)
        var origin = CGPoint(x: topLeft.x, y: topLeft.y - size.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(topLeft) }) ?? NSScreen.main {
            let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        }
        panel.setFrame(CGRect(origin: origin, size: size).integral, display: true)
        panel.orderFrontRegardless()
    }

    public func hide() {
        panel?.orderOut(nil)
    }

    @objc private func openPressed() {
        hide()
        onOpen?()
    }

    @objc private func dismissPressed() {
        hide()
        onDismiss?()
    }

    /// The card's content, also used for the offscreen render in the results doc.
    func makeContent(icon: MenuBarIconChoice = .cat) -> NSView {
        let title = NSTextField(wrappingLabelWithString: DocsBrailleHint.title)
        title.font = .boldSystemFont(ofSize: 13)
        // The menu bar icon before the title: where the card comes from, at a glance.
        let logo = NSImageView(image: MenuBarIcon.image(icon))
        logo.contentTintColor = .labelColor
        logo.setAccessibilityLabel("Hunch")
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([logo.widthAnchor.constraint(equalToConstant: MenuBarIcon.size.width),
                                     logo.heightAnchor.constraint(equalToConstant: MenuBarIcon.size.height)])
        let titleRow = NSStackView(views: [logo, title])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6
        let body = NSTextField(wrappingLabelWithString: DocsBrailleHint.body)
        body.font = .systemFont(ofSize: 12)
        let tip = NSTextField(wrappingLabelWithString: DocsBrailleHint.tip)
        tip.font = .systemFont(ofSize: 11)
        tip.textColor = .secondaryLabelColor
        title.preferredMaxLayoutWidth = Self.width - 32 - MenuBarIcon.size.width - 6
        for label in [body, tip] { label.preferredMaxLayoutWidth = Self.width - 32 }
        let open = NSButton(title: DocsBrailleHint.openButton, target: self, action: #selector(openPressed))
        open.bezelStyle = .push
        open.keyEquivalent = "\r"   // default-button look; the panel never takes keys
        open.hasDestructiveAction = false
        open.contentTintColor = .controlAccentColor
        let dismiss = NSButton(title: DocsBrailleHint.dismissButton, target: self, action: #selector(dismissPressed))
        dismiss.bezelStyle = .push
        let buttons = NSStackView(views: [NSView(), dismiss, open])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        let stack = NSStackView(views: [titleRow, body, tip, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        buttons.translatesAutoresizingMaskIntoConstraints = false
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.width),
            buttons.widthAnchor.constraint(equalToConstant: Self.width - 32),
        ])
        return background
    }

    private func makePanel() -> HintPanel {
        let p = HintPanel(contentRect: CGRect(x: 0, y: 0, width: Self.width, height: 160),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return p
    }
}
