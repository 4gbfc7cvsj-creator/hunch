import AppKit
import HunchCore

/// A word Hunch fixed that can still be changed, or one it found wrong and left (`isOpen`), where the
/// host shows it.
public struct FixMark: Sendable, Equatable {
    public var id: Int
    /// The fixed word's bounds, global AppKit coordinates.
    public var rect: CGRect
    /// What the user typed there.
    public var typed: String
    /// Not fixed: a dotted line instead of a solid one.
    public var isOpen: Bool

    public init(id: Int, rect: CGRect, typed: String, isOpen: Bool = false) {
        self.id = id
        self.rect = rect
        self.typed = typed
        self.isOpen = isOpen
    }
}

/// What the bubble over an underlined word offers.
public struct FixChoices: Sendable, Equatable {
    /// The word as typed.
    public var typed: String
    /// Other words it could be, likeliest first.
    public var alternatives: [String]
    /// The word isn't fixed: the last button leaves it as typed instead of putting `typed` back.
    public var isOpen: Bool

    public init(typed: String, alternatives: [String], isOpen: Bool = false) {
        self.typed = typed
        self.alternatives = alternatives
        self.isOpen = isOpen
    }
}

/// A line, a pulse or the bubble: never takes the keyboard, so typing always goes to the app.
private final class LinePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// A pulse: bumped by each run, so an older run's end doesn't hide a newer one.
    var run = 0
    var bar: CALayer?
    var isDotted = false
}

/// The lines under words autocorrect changed or would change, and the bubble a click on one opens
/// (`docs/features/autocorrect-underline.md`). Solid: fixed; it pulses when the fix goes in
/// (`FixPulse`). Dotted: not fixed. The bubble, just above the word, offers the other words it could be,
/// then "↺ <the word as typed>" for a fixed word or ✕ (leave as typed) for one that isn't. It never
/// takes the keyboard: typing on closes it and goes to the app.
/// Drawn only where the host gave the word's bounds (the caller passes no mark otherwise; the
/// shortcut still works). The lines never take clicks: a click is seen through a global monitor,
/// so it still reaches the host (and moves its caret there).
@MainActor
public final class FixUnderlinePresenter {
    /// A word was picked for a mark: an alternative or the word as typed; nil: leave it as typed (✕).
    public var onChoose: ((_ id: Int, _ word: String?) -> Void)?
    /// What to offer for a mark, asked when its bubble opens. Nil: nothing to offer, no bubble.
    public var choicesFor: ((_ id: Int) -> FixChoices?)?
    /// Whether a mark's word is still in the field (its line may be gone for want of bounds).
    public var isTracked: ((_ id: Int) -> Bool)?
    /// The bubble opened.
    public var onOpened: (() -> Void)?
    /// The page or text scrolled and came to rest: the lines, hidden meanwhile, need placing again.
    public var onScrolled: (() -> Void)?

    private var marks: [FixMark] = []
    private var lines: [LinePanel] = []
    private var pulses: [LinePanel] = []
    private var bubble: LinePanel?
    private var bubbleID: Int?
    private var bubbleTimeout: Task<Void, Never>?
    private var clickMonitor: Any?
    private var scrollMonitor: Any?
    /// Runs while the text scrolls and shortly after; no line is drawn meanwhile.
    private var scrollRest: Task<Void, Never>?

    /// An untouched bubble closes after this.
    public static let bubbleDuration: Duration = .seconds(30)
    static let scrollRestDelay: Duration = .milliseconds(250)

    public init() {}

    /// The marks to draw now (replaces the previous ones). A bubble whose word is gone closes.
    public func show(_ marks: [FixMark]) {
        // Looked up before or during a scroll: already out of place. `onScrolled` asks for them again.
        let marks = scrollRest != nil ? [] : marks.filter { $0.rect.width > 0.5 && $0.rect.height > 2 }
        self.marks = marks
        while lines.count < marks.count { lines.append(makeLine()) }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        for (i, line) in lines.enumerated() {
            guard i < marks.count else {
                line.orderOut(nil)
                continue
            }
            style(line, dotted: marks[i].isOpen, contrast: contrast)
            line.setFrame(marks[i].isOpen ? FixPulse.openRect(under: marks[i].rect)
                : FixPulse.restingRect(under: marks[i].rect), display: false)
            if marks[i].isOpen { dots(line) }
            line.orderFrontRegardless()
        }
        if let id = bubbleID, !marks.contains(where: { $0.id == id }), isTracked?(id) != true { dismissOffer() }
        if marks.isEmpty && bubbleID == nil { stopWatchingIfIdle() } else { watch() }
    }

    /// A pulse under each word just changed (global AppKit bounds): on at once, then it thins and
    /// fades in `FixPulse.duration`. Where the fix can still be undone, the resting line under it
    /// (`show`) is what stays.
    public func pulse(_ words: [CGRect], tone: FixPulse.Tone) {
        let words = words.filter { $0.width > 0.5 && $0.height > 2 }
        guard !words.isEmpty else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let color = (tone == .fixed ? NSColor.controlAccentColor : NSColor.systemGray).cgColor
        for word in words {
            let panel = pulses.first(where: { !$0.isVisible }) ?? {
                let p = makePulse()
                pulses.append(p)
                return p
            }()
            panel.run += 1
            let run = panel.run
            let frame = FixPulse.pulseRect(under: word)
            panel.setFrame(frame, display: false)
            guard let bar = panel.bar else { continue }
            let frames = FixPulse.frames(restHeight: FixPulse.restingRect(under: word).height, reduceMotion: reduceMotion)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bar.frame = CGRect(origin: .zero, size: frame.size)
            bar.cornerRadius = frame.height / 2
            bar.backgroundColor = color
            bar.removeAllAnimations()
            bar.opacity = 0
            CATransaction.setCompletionBlock { [weak panel] in
                MainActor.assumeIsolated {
                    guard let panel, panel.run == run else { return }
                    panel.orderOut(nil)
                }
            }
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = frames.map { NSNumber(value: $0.strength) }
            let thin = CAKeyframeAnimation(keyPath: "transform.scale.y")
            thin.values = frames.map { NSNumber(value: Double($0.scale)) }
            let group = CAAnimationGroup()
            group.animations = [fade, thin]
            group.duration = FixPulse.duration
            bar.add(group, forKey: "pulse")
            CATransaction.commit()
            panel.orderFrontRegardless()
        }
    }

    /// Everything off (focus left the field, text is being changed).
    public func hide() {
        scrollRest?.cancel()
        scrollRest = nil
        show([])
        dismissOffer()
    }

    /// Closes the bubble (a key reached the host, a click went elsewhere).
    public func dismissOffer() {
        bubbleTimeout?.cancel()
        bubbleTimeout = nil
        bubbleID = nil
        bubble?.orderOut(nil)
        bubble = nil
        if marks.isEmpty { stopWatchingIfIdle() }
    }

    public var isOffering: Bool { bubbleID != nil }

    // MARK: Clicks and scrolling

    private func watch() {
        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
                let point = NSEvent.mouseLocation
                MainActor.assumeIsolated { self?.clicked(at: point) }
            }
        }
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
                guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return }
                MainActor.assumeIsolated { self?.scrolled() }
            }
        }
    }

    /// Whether clicks and scrolling are being watched (for tests).
    var isWatching: Bool { scrollMonitor != nil }
    /// The lines on screen (for tests).
    var linesShowing: Int { lines.filter(\.isVisible).count }

    /// Keeps watching during a scroll, so its last event starts the wait, not its first.
    private func stopWatchingIfIdle() {
        if scrollRest == nil { stopWatching() }
    }

    private func stopWatching() {
        for monitor in [clickMonitor, scrollMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        clickMonitor = nil
        scrollMonitor = nil
    }

    /// The text may be moving under the lines: they hide until it rests.
    func scrolled() {
        scrollRest?.cancel()
        scrollRest = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.scrollRestDelay)
            guard !Task.isCancelled, let self else { return }
            // Still watching until the lines come back (`show`): the scroll may go on before that.
            self.scrollRest = nil
            self.onScrolled?()
        }
        for line in lines { line.orderOut(nil) }
        marks = []
        dismissOffer()
    }

    private func clicked(at point: CGPoint) {
        // Clicks in the bubble itself are this app's own events and never come here.
        guard let mark = marks.last(where: { $0.rect.insetBy(dx: -1, dy: -3).contains(point) }) else {
            dismissOffer()
            return
        }
        guard let choices = choicesFor?(mark.id) else { return }
        showBubble(for: mark, choices: choices)
    }

    // MARK: The bubble

    private func showBubble(for mark: FixMark, choices: FixChoices) {
        dismissOffer()
        let panel = makeBubble(choices)
        bubble = panel
        bubbleID = mark.id
        watch()
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = panel.contentView?.fittingSize ?? NSSize(width: 120, height: 28)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mark.rect.origin) }) ?? NSScreen.main
        let origin = FixBubbleLayout.origin(size: size, word: mark.rect, visible: screen?.visibleFrame ?? .infinite)
        panel.setFrame(NSRect(origin: origin, size: size).integral, display: true)
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        onOpened?()
        bubbleTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.bubbleDuration)
            guard !Task.isCancelled else { return }
            self?.dismissOffer()
        }
    }

    private func choose(_ word: String?) {
        guard let id = bubbleID else { return }
        dismissOffer()
        onChoose?(id, word)
    }

    // MARK: Panels

    private func setUp(_ p: NSPanel) {
        p.isFloatingPanel = true
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    private func makeLine() -> LinePanel {
        let p = LinePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        setUp(p)
        p.hasShadow = false
        p.ignoresMouseEvents = true
        let view = NSView()
        view.wantsLayer = true
        let dots = CAShapeLayer()
        dots.lineCap = .round
        dots.lineWidth = 2
        // Round caps on dashes of no length: dots.
        dots.lineDashPattern = [0, 4]
        view.layer?.addSublayer(dots)
        p.bar = dots
        p.contentView = view
        return p
    }

    private func style(_ line: LinePanel, dotted: Bool, contrast: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let strength = dotted ? FixPulse.openStrength(increaseContrast: contrast) : FixPulse.restStrength(increaseContrast: contrast)
        let color = NSColor.controlAccentColor.withAlphaComponent(strength).cgColor
        line.isDotted = dotted
        line.bar?.isHidden = !dotted
        (line.bar as? CAShapeLayer)?.strokeColor = color
        line.contentView?.layer?.backgroundColor = dotted ? nil : color
        line.contentView?.layer?.cornerRadius = dotted ? 0 : 0.75
    }

    private func dots(_ line: LinePanel) {
        guard let shape = line.bar as? CAShapeLayer else { return }
        let size = line.frame.size
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 1, y: size.height / 2))
        path.addLine(to: CGPoint(x: max(1, size.width - 1), y: size.height / 2))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = CGRect(origin: .zero, size: size)
        shape.path = path
        CATransaction.commit()
    }

    private func makePulse() -> LinePanel {
        let p = LinePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        setUp(p)
        p.hasShadow = false
        p.ignoresMouseEvents = true
        // Above the resting lines, so the pulse fades out over the line that stays.
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        let view = NSView()
        view.wantsLayer = true
        let bar = CALayer()
        bar.opacity = 0
        view.layer?.addSublayer(bar)
        p.bar = bar
        p.contentView = view
        return p
    }

    private func makeBubble(_ choices: FixChoices) -> LinePanel {
        let p = LinePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        setUp(p)
        p.hasShadow = true
        p.contentView = FixBubbleView(choices) { [weak self] in self?.choose($0) }
        return p
    }
}

extension FixUnderlinePresenter {
    /// The bubble drawn offscreen, for looking at it without the app running.
    public static func snapshot(_ choices: FixChoices, dark: Bool, hovering: Bool = false) -> NSBitmapImageRep? {
        let view = FixBubbleView(choices) { _ in }
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        if hovering { view.highlightFirst() }
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: image)
        return image
    }
}

/// The bubble's content, a capsule like the system's own: the words in a row with thin dividers, then ✕ or
/// "↺ <typed>".
final class FixBubbleView: NSVisualEffectView {
    private static let height: CGFloat = 26
    private var buttons: [BubbleButton] = []

    init(_ choices: FixChoices, choose: @escaping (String?) -> Void) {
        super.init(frame: .zero)
        material = .popover
        state = .active
        blendingMode = .behindWindow
        wantsLayer = true
        layer?.masksToBounds = true

        let last = choices.isOpen
            ? BubbleButton("", symbol: "xmark", label: "Leave as typed") { choose(nil) }
            : BubbleButton(choices.typed, symbol: "arrow.uturn.backward", label: "Change back to \(choices.typed)",
                           maxWidth: 180) { choose(choices.typed) }
        last.toolTip = last.accessibilityLabel()
        let words = choices.alternatives.prefix(FixBubbleLayout.maxWords)
        let between: CGFloat = 5  // a divider with its space
        let trailing = last.fittingSize.width + between + 6
        let fit = FixBubbleLayout.fit(widths: words.map { BubbleButton.width($0) + between }, trailing: trailing)
        buttons = words.prefix(fit.count).map { word in
            BubbleButton(word, label: word, maxWidth: fit.wraps ? FixBubbleLayout.maxWidth - trailing : nil,
                         wraps: fit.wraps) { choose(word) }
        } + [last]
        var views: [NSView] = []
        for button in buttons {
            if !views.isEmpty { views.append(Self.divider()) }
            views.append(button)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 3, bottom: 2, right: 3)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.height),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func highlightFirst() { buttons.first?.isHighlighted = true }

    private static func divider() -> NSView {
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = .separatorColor
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 14).isActive = true
        return line
    }

    override func layout() {
        super.layout()
        // Round ends; a wrapped word keeps the one-line radius.
        layer?.cornerRadius = min(bounds.height, Self.height) / 2
        maskImage = Self.mask(radius: min(bounds.height, Self.height) / 2)
    }

    override func updateLayer() {
        super.updateLayer()
        // An edge, since the bubble can lie on its own color.
        layer?.borderWidth = 0.5
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.2).cgColor
        }
    }

    /// The panel's shadow follows the mask.
    private static func mask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// One clickable word in the bubble; highlighted under the pointer. With a `symbol` it is the last,
/// quieter button.
private final class BubbleButton: NSView {
    private static let font = NSFont.systemFont(ofSize: 13)
    private static let inset: CGFloat = 8
    private let action: () -> Void
    private let title: NSTextField
    private let icon: NSImageView?
    private let color: NSColor
    private var tracking: NSTrackingArea?

    static func width(_ word: String) -> CGFloat {
        (word as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 4 + inset * 2
    }

    init(_ text: String, symbol: String? = nil, label: String, maxWidth: CGFloat? = nil, wraps: Bool = false,
         action: @escaping () -> Void) {
        self.action = action
        title = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        color = symbol == nil ? .labelColor : .secondaryLabelColor
        icon = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }.map { NSImageView(image: $0) }
        super.init(frame: .zero)
        wantsLayer = true
        title.font = Self.font
        title.textColor = color
        title.isSelectable = false
        title.isHidden = text.isEmpty
        icon?.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        icon?.contentTintColor = color
        if let maxWidth {
            if wraps {
                title.maximumNumberOfLines = 2
                title.preferredMaxLayoutWidth = maxWidth - Self.inset * 2
            } else {
                title.lineBreakMode = .byTruncatingTail
                title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            }
            title.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth - Self.inset * 2).isActive = true
        }
        let stack = NSStackView(views: [icon, title].compactMap { $0 })
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 22),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { nil }

    var isHighlighted = false {
        didSet {
            layer?.backgroundColor = isHighlighted ? NSColor.selectedContentBackgroundColor.cgColor : nil
            title.textColor = isHighlighted ? .alternateSelectedControlTextColor : color
            icon?.contentTintColor = isHighlighted ? .alternateSelectedControlTextColor : color
        }
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.height, 22) / 2
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { isHighlighted = true }
    override func mouseExited(with event: NSEvent) { isHighlighted = false }
}
