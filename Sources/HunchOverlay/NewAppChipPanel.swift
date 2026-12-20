import AppKit
import HunchCore

/// A borderless floating card panel that never takes focus (new-app chip, Screen card).
final class ChipPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The new-app chip (`NewAppChip`): a small card at the corner of the text field with switches for
/// Suggestions and Autocorrect in this app or site, a settings button and ×. Never takes focus, so
/// its controls work with a click while typing stays in the app.
@MainActor
public final class NewAppChipPanel: NSObject {
    /// What the chip shows.
    public struct Content {
        public var placeName: String
        /// nil: the switch isn't shown (the feature is off in general).
        public var suggestions: Bool?
        public var autocorrect: Bool?
        public var icon: MenuBarIconChoice

        public init(placeName: String, suggestions: Bool?, autocorrect: Bool?, icon: MenuBarIconChoice = .cat) {
            self.placeName = placeName
            self.suggestions = suggestions
            self.autocorrect = autocorrect
            self.icon = icon
        }
    }

    public enum Action {
        case suggestions(Bool)
        case autocorrect(Bool)
        case openSettings
        case close
    }

    private var panel: ChipPanel?
    private var onAction: ((Action) -> Void)?
    private var suggestionsSwitch: ChipSwitch?
    private var autocorrectSwitch: ChipSwitch?

    public var isShowing: Bool { panel?.isVisible == true }

    /// Shows the chip next to `field` (AppKit global; nil: the window's corner).
    public func show(_ content: Content, field: CGRect?, window: CGRect?, onAction: @escaping (Action) -> Void) {
        self.onAction = onAction
        let panel = self.panel ?? Self.makePanel()
        self.panel = panel
        panel.contentView = makeContent(content)
        place(field: field, window: window)
        panel.orderFrontRegardless()
    }

    /// Moves a showing chip to a new field (same place, another box).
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

    @objc private func suggestionsChanged(_ sender: ChipSwitch) { onAction?(.suggestions(sender.isOn)) }
    @objc private func autocorrectChanged(_ sender: ChipSwitch) { onAction?(.autocorrect(sender.isOn)) }
    @objc private func settingsPressed() {
        hide()
        onAction?(.openSettings)
    }
    @objc private func closePressed() {
        hide()
        onAction?(.close)
    }

    /// The chip's content, also used for the offscreen render.
    func makeContent(_ content: Content) -> NSView {
        let logo = NSImageView(image: MenuBarIcon.image(content.icon))
        logo.contentTintColor = .labelColor
        logo.setAccessibilityLabel("Hunch")
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([logo.widthAnchor.constraint(equalToConstant: MenuBarIcon.size.width),
                                     logo.heightAnchor.constraint(equalToConstant: MenuBarIcon.size.height)])
        let title = NSTextField(labelWithString: NewAppChip.title(placeName: content.placeName))
        title.font = .boldSystemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let settings = Self.iconButton("gearshape", help: NewAppChip.settingsHelp(placeName: content.placeName),
                                       target: self, action: #selector(settingsPressed))
        let close = Self.iconButton("xmark", help: NewAppChip.closeHelp, target: self, action: #selector(closePressed))
        let titleRow = NSStackView(views: [logo, title, NSView(), settings, close])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6

        var switches: [NSView] = []
        suggestionsSwitch = nil
        autocorrectSwitch = nil
        if let on = content.suggestions {
            let (row, sw) = Self.switchRow(NewAppChip.suggestionsLabel, on: on, target: self,
                                           action: #selector(suggestionsChanged(_:)))
            suggestionsSwitch = sw
            switches.append(row)
        }
        if let on = content.autocorrect {
            let (row, sw) = Self.switchRow(NewAppChip.autocorrectLabel, on: on, target: self,
                                           action: #selector(autocorrectChanged(_:)))
            autocorrectSwitch = sw
            switches.append(row)
        }
        let switchRow = NSStackView(views: switches)
        switchRow.orientation = .horizontal
        switchRow.spacing = 14

        let stack = NSStackView(views: [titleRow, switchRow])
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
            stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 250),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
        ])
        return background
    }

    static func iconButton(_ symbol: String, help: String, target: AnyObject, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage()
        let b = NSButton(image: image, target: target, action: action)
        b.isBordered = false
        b.bezelStyle = .regularSquare
        b.imageScaling = .scaleProportionallyDown
        b.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = help
        b.setAccessibilityLabel(help)
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 18),
                                     b.heightAnchor.constraint(equalToConstant: 18)])
        return b
    }

    static func switchRow(_ label: String, on: Bool, target: AnyObject, action: Selector) -> (NSView, ChipSwitch) {
        let sw = ChipSwitch()
        sw.isOn = on
        sw.target = target
        sw.action = action
        sw.setAccessibilityLabel(label)
        let text = NSTextField(labelWithString: label)
        text.font = .systemFont(ofSize: 11)
        let row = NSStackView(views: [sw, text])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        return (row, sw)
    }

    static func makePanel() -> ChipPanel {
        let p = ChipPanel(contentRect: CGRect(x: 0, y: 0, width: 280, height: 60),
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

/// The chip's switch: green when on, like a switch in an active window. A plain `NSSwitch` draws
/// gray in the chip, which never becomes the active window (typing stays in the app).
final class ChipSwitch: NSControl {
    static let size = CGSize(width: 26, height: 15)

    var isOn = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(isOn ? 1 : 0)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: CGRect(origin: frameRect.origin, size: Self.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
        setAccessibilityValue(0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unused") }

    override var intrinsicContentSize: NSSize { Self.size }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        isOn.toggle()
        sendAction(action, to: target)
    }

    override func accessibilityPerformPress() -> Bool {
        isOn.toggle()
        sendAction(action, to: target)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = track.height / 2
        let trackPath = NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius)
        (isOn ? NSColor.systemGreen : NSColor.labelColor.withAlphaComponent(0.18)).setFill()
        trackPath.fill()
        let inset: CGFloat = 1.5
        let d = track.height - inset * 2
        let x = isOn ? track.maxX - inset - d : track.minX + inset
        let knob = CGRect(x: x, y: track.minY + inset, width: d, height: d)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowOffset = CGSize(width: 0, height: -0.5)
        shadow.shadowBlurRadius = 1
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: knob).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}
