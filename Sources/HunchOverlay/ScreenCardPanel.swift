import AppKit
import HunchCore

/// The Screen card (`ScreenCard`): a small card at the corner of the text field saying Hunch needs
/// the screen to find where you're typing in this app, with a Screen context switch and ×. Never takes
/// focus, so the switch works with a click while typing stays in the app. Placed like the new-app chip.
@MainActor
public final class ScreenCardPanel: NSObject {
    public struct Content {
        public var placeName: String
        public var on: Bool
        public var icon: MenuBarIconChoice

        public init(placeName: String, on: Bool, icon: MenuBarIconChoice = .cat) {
            self.placeName = placeName
            self.on = on
            self.icon = icon
        }
    }

    public enum Action {
        case screen(Bool)
        case close
    }

    private var panel: ChipPanel?
    private var onAction: ((Action) -> Void)?

    public var isShowing: Bool { panel?.isVisible == true }

    /// Shows the card next to `field` (AppKit global; nil: the window's corner).
    public func show(_ content: Content, field: CGRect?, window: CGRect?, onAction: @escaping (Action) -> Void) {
        self.onAction = onAction
        let panel = self.panel ?? NewAppChipPanel.makePanel()
        self.panel = panel
        panel.contentView = makeContent(content)
        place(field: field, window: window)
        panel.orderFrontRegardless()
    }

    /// Moves a showing card to a new field (same app, another box).
    public func place(field: CGRect?, window: CGRect?) {
        guard let panel, let content = panel.contentView else { return }
        let size = content.fittingSize
        let anchor = (field ?? window).map { CGPoint(x: $0.minX + 1, y: $0.maxY - 1) }
        let screen = anchor.flatMap { a in NSScreen.screens.first { $0.frame.contains(a) } } ?? NSScreen.main
        let visible = (screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 4, dy: 4)
        let frame = NewAppChip.frame(size: size, field: field, window: window, visible: visible)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    public func hide() {
        panel?.orderOut(nil)
    }

    @objc private func screenChanged(_ sender: ChipSwitch) { onAction?(.screen(sender.isOn)) }
    @objc private func closePressed() {
        hide()
        onAction?(.close)
    }

    /// The card's content, also used for an offscreen render.
    func makeContent(_ content: Content) -> NSView {
        let logo = NSImageView(image: MenuBarIcon.image(content.icon))
        logo.contentTintColor = .labelColor
        logo.setAccessibilityLabel("Hunch")
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([logo.widthAnchor.constraint(equalToConstant: MenuBarIcon.size.width),
                                     logo.heightAnchor.constraint(equalToConstant: MenuBarIcon.size.height)])
        let title = NSTextField(labelWithString: ScreenCard.title(placeName: content.placeName))
        title.font = .boldSystemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let close = NewAppChipPanel.iconButton("xmark", help: ScreenCard.closeHelp, target: self,
                                               action: #selector(closePressed))
        let titleRow = NSStackView(views: [logo, title, NSView(), close])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6

        let body = NSTextField(wrappingLabelWithString: ScreenCard.body(placeName: content.placeName))
        body.font = .systemFont(ofSize: 11)
        body.textColor = .secondaryLabelColor
        body.preferredMaxLayoutWidth = 280
        let (switchRow, _) = NewAppChipPanel.switchRow(ScreenCard.switchLabel, on: content.on, target: self,
                                                       action: #selector(screenChanged(_:)))

        let stack = NSStackView(views: [titleRow, body, switchRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 9, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            titleRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -18),
            stack.widthAnchor.constraint(equalToConstant: 300),
        ])
        return background
    }
}
