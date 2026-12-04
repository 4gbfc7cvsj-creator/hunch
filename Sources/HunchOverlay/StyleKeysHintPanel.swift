import AppKit
import HunchCore

private final class StyleHintPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The one-time style keys hint (`StyleKeysHint`): a small card under the caret with a Got It button.
/// Never takes focus, so typing goes on in the field.
@MainActor
public final class StyleKeysHintPanel: NSObject {
    private var panel: StyleHintPanel?
    private var onDismiss: (() -> Void)?

    public static let width: CGFloat = 300

    public override init() { super.init() }

    public var isShowing: Bool { panel?.isVisible == true }

    /// Shows the card with its top-left at `topLeft` (AppKit global), kept on screen.
    public func show(topLeft: CGPoint, body: String, icon: MenuBarIconChoice = .cat, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = makeContent(body: body, icon: icon)
        let size = panel.contentView?.fittingSize ?? CGSize(width: Self.width, height: 110)
        var origin = CGPoint(x: topLeft.x, y: topLeft.y - size.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(topLeft) }) ?? NSScreen.main {
            let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        }
        panel.setFrame(CGRect(origin: origin, size: size).integral, display: true)
        panel.orderFrontRegardless()
    }

    public func hide() { panel?.orderOut(nil) }

    @objc private func dismissPressed() {
        hide()
        onDismiss?()
    }

    /// The card's content, also used for the offscreen render in the results doc.
    public func makeContent(body text: String, icon: MenuBarIconChoice = .cat) -> NSView {
        let title = NSTextField(wrappingLabelWithString: StyleKeysHint.title)
        title.font = .boldSystemFont(ofSize: 13)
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
        let body = NSTextField(wrappingLabelWithString: text)
        body.font = .systemFont(ofSize: 12)
        title.preferredMaxLayoutWidth = Self.width - 32 - MenuBarIcon.size.width - 6
        body.preferredMaxLayoutWidth = Self.width - 32
        let dismiss = NSButton(title: StyleKeysHint.dismissButton, target: self, action: #selector(dismissPressed))
        dismiss.bezelStyle = .push
        let buttons = NSStackView(views: [NSView(), dismiss])
        buttons.orientation = .horizontal
        let stack = NSStackView(views: [titleRow, body, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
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

    private func makePanel() -> StyleHintPanel {
        let p = StyleHintPanel(contentRect: CGRect(x: 0, y: 0, width: Self.width, height: 110),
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
