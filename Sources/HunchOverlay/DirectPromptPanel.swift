import AppKit
import HunchCore

/// What the direct-prompt panel tells its owner.
@MainActor
public protocol DirectPromptPanelDelegate: AnyObject {
    /// A new question (the first, or a follow-up).
    func promptPanel(didAsk question: String)
    /// The newest question was edited: ask it again in its place.
    func promptPanel(didEditPrompt prompt: String)
    func promptPanelRetry()
    func promptPanel(didAccept answer: String)
    func promptPanelDidCancel()
}

/// Direct prompts as a chat: every question and answer stays in the scrolling transcript, the
/// newest answer streams in at the bottom, and the box under it asks the next question. Nothing in
/// the host changes until Insert, which puts in the newest answer (or the text selected in the
/// transcript).
///
/// Keys: Return asks; ↑ in the empty box brings back the newest question to edit (Return asks it
/// again in its place); ⌘Return or Tab in the empty box inserts; ⌘R retries; Esc cancels.
@MainActor
public final class DirectPromptPanel: NSObject {
    public weak var delegate: DirectPromptPanelDelegate?

    private let panel: KeyPanel
    private let title = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "Online")
    private let status = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let transcript = NSTextView()
    private let scroll = NSScrollView()
    private let input = NSTextField()
    private let hint = NSTextField(labelWithString: "↩ Ask   ↑ Edit last   ⌘↩ Insert   Esc Cancel")
    private let copyButton = NSButton(title: "Copy", target: nil, action: nil)
    private let retryButton = NSButton(title: "Retry", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let insertButton = NSButton(title: "Insert", target: nil, action: nil)

    private var modelName = ""
    private var turns: [ChatTurn] = []
    private var generating = false
    /// The box holds the newest question for editing (↑).
    private var editingLast = false

    static let size = NSSize(width: 580, height: 460)

    public override init() {
        panel = KeyPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                         styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .resizable],
                         backing: .buffered, defer: true)
        super.init()
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.minSize = NSSize(width: 420, height: 280)
        panel.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        build()
    }

    public var isVisible: Bool { panel.isVisible }
    public var isGenerating: Bool { generating }

    private func build() {
        let content = NSVisualEffectView()
        content.material = .popover
        content.blendingMode = .behindWindow
        content.state = .active
        panel.contentView = content

        title.font = .boldSystemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingTail
        badge.font = .systemFont(ofSize: 10, weight: .medium)
        badge.textColor = .systemOrange
        badge.toolTip = "These prompts are sent to an online service."
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        transcript.isEditable = false
        transcript.isSelectable = true
        transcript.isRichText = true
        transcript.textContainerInset = NSSize(width: 8, height: 8)
        transcript.isVerticallyResizable = true
        transcript.autoresizingMask = [.width]
        transcript.textContainer?.widthTracksTextView = true
        transcript.drawsBackground = false
        scroll.documentView = transcript
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let scrollBox = NSBox()
        scrollBox.boxType = .custom
        scrollBox.cornerRadius = 6
        scrollBox.borderColor = .separatorColor
        scrollBox.fillColor = .textBackgroundColor.withAlphaComponent(0.6)
        scrollBox.contentView = scroll
        scrollBox.contentViewMargins = .zero

        input.font = .systemFont(ofSize: 13)
        input.focusRingType = .none
        input.usesSingleLineMode = false
        input.cell?.wraps = true
        input.cell?.isScrollable = false
        input.maximumNumberOfLines = 5
        // Suggestions and autocorrect work here like in any app's field.
        input.setAccessibilityIdentifier(OwnTextInputs.identifierPrefix + "directPrompt")

        hint.font = .systemFont(ofSize: 10)
        hint.textColor = .secondaryLabelColor
        for (button, action) in [(copyButton, #selector(copyPressed)), (retryButton, #selector(retryPressed)),
                                 (cancelButton, #selector(cancelPressed)), (insertButton, #selector(insertPressed))] {
            button.target = self
            button.action = action
            button.bezelStyle = .push
        }
        insertButton.keyEquivalent = "\r"
        insertButton.keyEquivalentModifierMask = [.command]
        insertButton.toolTip = "Puts the newest answer (or the text selected above) in place of the prefix and prompt."

        let top = NSStackView(views: [title, badge, spinner, status])
        top.spacing = 8
        let bottom = NSStackView(views: [hint, NSView(), copyButton, retryButton, cancelButton, insertButton])
        bottom.spacing = 8
        bottom.setHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [top, scrollBox, input, bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 30, left: 14, bottom: 12, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        var constraints = [
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scrollBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ]
        for view in [scrollBox, input, bottom] as [NSView] {
            constraints.append(view.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 14))
            constraints.append(view.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -14))
        }
        NSLayoutConstraint.activate(constraints)
        scrollBox.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    /// Opens the panel below the caret (above it when there's no room) without activating Hunch.
    public func show(near caret: CGRect, modelName: String, online: Bool) {
        self.modelName = modelName
        title.stringValue = "Ask \(modelName)"
        badge.isHidden = !online
        turns = []
        editingLast = false
        transcript.textStorage?.setAttributedString(NSAttributedString())
        input.stringValue = ""
        input.placeholderString = "Ask \(modelName)…"
        status.stringValue = ""
        let screen = NSScreen.screens.first { $0.frame.intersects(caret) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = panel.frame.size.width > 10 ? panel.frame.size : Self.size
        var origin = NSPoint(x: caret.minX - 20, y: caret.minY - size.height - 8)
        if origin.y < visible.minY { origin.y = caret.maxY + 8 }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        updateButtons()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(input)
    }

    public func hide() {
        generating = false
        spinner.stopAnimation(nil)
        panel.orderOut(nil)
    }

    /// The conversation so far; `streaming` is the answer being written to the last question (nil
    /// when none is).
    public func show(turns: [ChatTurn], streaming: String?) {
        guard panel.isVisible else { return }
        self.turns = turns
        generating = streaming != nil
        if generating {
            spinner.startAnimation(nil)
            status.stringValue = ""
        } else {
            spinner.stopAnimation(nil)
        }
        let atBottom = isScrolledToBottom
        transcript.textStorage?.setAttributedString(render(turns, streaming: streaming))
        if atBottom || generating { transcript.scrollToEndOfDocument(nil) }
        updateButtons()
    }

    public func showError(_ message: String) {
        generating = false
        spinner.stopAnimation(nil)
        status.stringValue = message
        updateButtons()
    }

    private var isScrolledToBottom: Bool {
        let visible = scroll.contentView.documentVisibleRect
        return visible.maxY >= transcript.bounds.maxY - 24
    }

    private var latestAnswer: String? {
        guard let last = turns.last, last.role == .assistant else { return nil }
        return last.text
    }

    /// The text Insert and Copy use: the selection in the transcript, else the newest answer.
    private var chosenText: String? {
        let range = transcript.selectedRange()
        if range.length > 0, let storage = transcript.textStorage {
            let picked = (storage.string as NSString).substring(with: range)
            if !picked.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return picked }
        }
        return latestAnswer.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    private func updateButtons() {
        let ready = !generating && chosenText != nil
        insertButton.isEnabled = ready
        copyButton.isEnabled = ready
        retryButton.isEnabled = !generating && turns.contains { $0.role == .user }
    }

    private func render(_ turns: [ChatTurn], streaming: String?) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let label = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let body = NSFont.systemFont(ofSize: 13)
        let spacing = NSMutableParagraphStyle()
        spacing.paragraphSpacing = 4
        func add(_ text: String, font: NSFont, color: NSColor) {
            out.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color,
                                                                     .paragraphStyle: spacing]))
        }
        var all = turns.map { ($0.role, $0.text) }
        if let streaming { all.append((.assistant, streaming.isEmpty ? "…" : streaming)) }
        for (index, (role, text)) in all.enumerated() {
            if index > 0 { add("\n\n", font: body, color: .labelColor) }
            switch role {
            case .user:
                add("You\n", font: label, color: .secondaryLabelColor)
                add(text, font: body, color: .secondaryLabelColor)
            case .assistant:
                add("\(modelName)\n", font: label, color: .controlAccentColor)
                add(text, font: body, color: .labelColor)
            }
        }
        return out
    }

    // MARK: Actions

    @objc private func copyPressed() {
        guard let text = chosenText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        status.stringValue = "Copied."
    }

    @objc private func retryPressed() {
        guard !generating else { return }
        status.stringValue = ""
        delegate?.promptPanelRetry()
    }

    @objc private func cancelPressed() { delegate?.promptPanelDidCancel() }
    @objc private func insertPressed() { accept() }

    private func accept() {
        guard !generating, let text = chosenText else { return }
        delegate?.promptPanel(didAccept: text)
    }

    private func submit() {
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !generating else { return }
        input.stringValue = ""
        status.stringValue = ""
        let edit = editingLast
        editingLast = false
        input.placeholderString = "Ask a follow-up…"
        if edit { delegate?.promptPanel(didEditPrompt: text) } else { delegate?.promptPanel(didAsk: text) }
    }

    private var inputFocused: Bool { panel.firstResponder === input.currentEditor() }
    private var inputEmpty: Bool { input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Panel-wide keys, before the focused control sees them. True = handled.
    private func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 53:  // Escape: leave editing the last question first, else cancel
            if editingLast {
                editingLast = false
                input.stringValue = ""
                status.stringValue = ""
                return true
            }
            delegate?.promptPanelDidCancel()
            return true
        case 36, 76:  // Return, Enter
            if mods == .command { accept(); return true }
            if mods == .shift || mods == .option { return false }  // a newline in the box
            guard mods.isEmpty, inputFocused else { return false }
            submit()
            return true
        case 126:  // Up arrow: edit the newest question
            guard mods.isEmpty, inputFocused, inputEmpty, !generating,
                  let last = turns.last(where: { $0.role == .user }) else { return false }
            editingLast = true
            input.stringValue = last.text
            status.stringValue = "Editing your last prompt: Return asks it again."
            return true
        case 48:  // Tab
            if mods.isEmpty, inputEmpty { accept(); return true }
            return false
        default:
            if mods == .command || mods == [.command, .shift], let c = event.charactersIgnoringModifiers?.lowercased() {
                // Hunch isn't the active app, so its Edit menu doesn't see these: do them here.
                let edit: Selector? = switch (c, mods == .command) {
                case ("a", true): #selector(NSText.selectAll(_:))
                case ("c", true): #selector(NSText.copy(_:))
                case ("x", true): #selector(NSText.cut(_:))
                case ("v", true): #selector(NSText.paste(_:))
                case ("z", true): Selector(("undo:"))
                case ("z", false): Selector(("redo:"))
                default: nil
                }
                if let edit { return NSApp.sendAction(edit, to: nil, from: panel) }
                if c == "r", mods == .command { retryPressed(); return true }
            }
            return false
        }
    }
}
