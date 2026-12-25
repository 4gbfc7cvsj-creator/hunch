import Foundation
import HunchCore

/// One Accessibility element of a window, as screen context reads it (docs/features/ax-screen-context.md).
/// `value` holds text only: static text, and read-only text areas (Messages' bubbles); never a box the
/// user types in.
public struct ScreenAXNode: Sendable, Equatable {
    public var role: String
    public var subrole: String
    public var title: String
    public var label: String
    public var value: String
    public var domID: String
    public var domClasses: [String]
    /// The app's focused element (the text box being typed in).
    public var focused: Bool
    public var children: [ScreenAXNode]

    public init(role: String, subrole: String = "", title: String = "", label: String = "", value: String = "",
                domID: String = "", domClasses: [String] = [], focused: Bool = false, children: [ScreenAXNode] = []) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.value = value
        self.domID = domID
        self.domClasses = domClasses
        self.focused = focused
        self.children = children
    }

    /// What the element is called: its description, else its title (Slack puts a row's summary in either).
    var name: String { label.isEmpty ? title : label }

    /// The text of every static text under this node, in order.
    func staticTexts() -> [String] {
        var out: [String] = []
        func walk(_ n: ScreenAXNode) {
            if n.role == "AXStaticText", !n.value.isEmpty { out.append(n.value) }
            n.children.forEach(walk)
        }
        walk(self)
        return out
    }
}

/// Screen context read through Accessibility in apps that share their conversation well, instead of a
/// screenshot: the messages around the text box, each with who wrote it, in the same "Me: …" / "Name: …"
/// shape `ScreenTextPipeline` gives, so everything downstream reads it unchanged.
public enum AXChatScreen {
    public enum Kind: String, Sendable, Equatable {
        case messages, slack, claude
        /// Mail's reply window: the email being answered (`AXPageScreen`).
        case mail
        /// Any web page, in a browser tab or an app built on one: the page's main text (`AXPageScreen`).
        case web
    }

    static let apps: [String: Kind] = [
        "com.apple.MobileSMS": .messages,
        "com.tinyspeck.slackmacgap": .slack,
        "com.anthropic.claudefordesktop": .claude,
        "com.apple.mail": .mail,
        "com.openai.codex": .web,
    ]

    /// On by default; off with `defaults write <bundle id> HunchAXScreen -bool NO` or `HUNCH_AX_SCREEN=0`
    /// (A/B against screenshots).
    public static let enabled: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_AX_SCREEN"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "HunchAXScreen") as? Bool ?? true
    }()

    /// Eval only (off by default): in these apps also read a screenshot at the same moment, so eval
    /// captures hold both reads (`screenOCR`). `HUNCH_AX_SCREEN_DUAL=1` or
    /// `defaults write <bundle id> HunchAXScreenDual -bool YES`.
    public static let dualRead: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_AX_SCREEN_DUAL"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "HunchAXScreenDual") as? Bool ?? false
    }()

    /// The app's reader, nil when the app is read from a screenshot. Listed apps use their own reader
    /// (Slack and Claude are web pages inside and report their site, "app.slack.com", "claude.ai", like a
    /// browser tab); a browser tab uses the general page reader. A site is read only where screen
    /// context is on for it, as for a screenshot (the caller's gates).
    public static func kind(bundleID: String, urlHost: String? = nil, enabled: Bool = AXChatScreen.enabled) -> Kind? {
        guard enabled else { return nil }
        if let kind = apps[bundleID] { return kind }
        return urlHost != nil && AutoCategories.browserApps.contains(bundleID) ? .web : nil
    }

    /// Whether the app's change signals bring a fresh read (and a new suggestion for someone else's new
    /// message): chat apps, not web pages in a browser or Mail.
    public static func watchesChanges(_ kind: Kind, bundleID: String) -> Bool {
        switch kind {
        case .messages, .slack, .claude: true
        case .mail: false
        case .web: apps[bundleID] == .web
        }
    }

    /// One line of the conversation, oldest first.
    public struct Line: Sendable, Equatable {
        public enum Speaker: Sendable, Equatable {
            case me
            /// Someone else, by name when the app gives one.
            case them(String?)
        }
        /// nil: not a message (a date divider).
        public var speaker: Speaker?
        public var text: String

        public init(speaker: Speaker?, text: String) {
            self.speaker = speaker
            self.text = text
        }
    }

    /// Apps whose conversation the voice conversation mode reads through these readers rather than
    /// message articles (`ChatTranscript`): their chats have no articles. Claude has them, and Mail and
    /// web pages are not chats.
    public static func readsVoiceConversation(_ kind: Kind) -> Bool {
        kind == .messages || kind == .slack
    }

    /// Lines as the voice conversation mode's messages: who wrote each, and the text to read aloud.
    /// Date dividers are left out. No app ids: a message is known by its text.
    public static func chatMessages(_ lines: [Line]) -> [ChatMessage] {
        lines.compactMap { line in
            guard let speaker = line.speaker else { return nil }
            let author: ChatAuthor = speaker == .me ? .me : .them
            return ChatMessage(author: author, text: line.text, spoken: SpokenText.clean(line.text))
        }
    }

    /// The conversation in `root` (the focused window). nil when the app's conversation isn't found, so
    /// the caller can fall back to a screenshot; empty when it is there with nothing in it.
    public static func lines(_ kind: Kind, root: ScreenAXNode, sent: [String] = []) -> [Line]? {
        switch kind {
        case .messages: return messagesLines(root, sent: sent)
        case .slack: return slackLines(root, sent: sent)
        case .claude: return claudeLines(root, sent: sent)
        case .mail: return AXPageScreen.mailLines(root)
        case .web: return AXPageScreen.webLines(root)
        }
    }

    // MARK: Messages

    /// Messages: the transcript is a group labeled "Messages"; each bubble is a group labeled
    /// "<sender>, [Reply…, ]<text>, <time>" ("Your iMessage" for the writer's), its text in a read-only
    /// text area. "Reply Preview" groups quote an earlier bubble; status lines ("Read 9:43 PM") and date
    /// dividers are static text in unlabeled groups.
    static func messagesLines(_ root: ScreenAXNode, sent: [String]) -> [Line]? {
        guard let transcript = first(in: root, where: { $0.role == "AXGroup" && $0.name == "Messages"
                                                        && $0.children.contains { !$0.name.isEmpty } })
        else { return nil }
        let sentKeys = Set(sent.map(matchKey))
        var out: [Line] = []
        for child in transcript.children {
            let label = clean(child.name)
            if label.isEmpty {
                // A date divider; delivery status ("Read 9:43 PM", "Delivered") is left out.
                for text in child.staticTexts().map(clean) where !text.isEmpty && !isMessagesStatus(text) {
                    out.append(Line(speaker: nil, text: text))
                }
                continue
            }
            let parts = label.components(separatedBy: ", ")
            guard parts.count >= 2, !parts.contains("Reply Preview") else { continue }
            let sender = parts[0]
            let text = firstReadOnlyText(child).map(clean) ?? messagesLabelText(parts)
            guard !text.isEmpty else { continue }
            // Messages names every bubble's sender; sent messages only settle a bubble without one.
            let mine = sender.hasPrefix("Your ") || (sender.isEmpty && isSent(text, sentKeys))
            out.append(Line(speaker: mine ? .me : .them(sender), text: text))
        }
        return out
    }

    /// A bubble's text from its label when it has no text area (a long or old bubble): the parts
    /// between the sender (and "Reply…") and the time.
    static func messagesLabelText(_ parts: [String]) -> String {
        var body = Array(parts.dropFirst())
        if body.first == "Reply…" { body.removeFirst() }
        if let last = body.last, isTimeStamp(last) { body.removeLast() }
        return body.joined(separator: ", ").trimmingCharacters(in: .whitespaces)
    }

    static func isMessagesStatus(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["read", "delivered", "sent", "not delivered", "kept", "edited"].contains { lower == $0 || lower.hasPrefix($0 + " ") }
    }

    private static func firstReadOnlyText(_ n: ScreenAXNode) -> String? {
        if n.role == "AXTextArea", !n.value.isEmpty { return n.value }
        for c in n.children { if let t = firstReadOnlyText(c) { return t } }
        return nil
    }

    // MARK: Slack

    /// Slack: messages are rows of a content list ("Name: text. 6:05 PM. 2 reactions." as the row's
    /// label, even for a follow-up that hides the name on screen); the message itself is the row's
    /// document, after the header (sender button, badges, the time link). The writer is the sidebar row
    /// marked "(you…)". With a thread open there are two lists: the one beside the text box is read.
    static func slackLines(_ root: ScreenAXNode, sent: [String]) -> [Line]? {
        let lists = paths(in: root, where: { $0.role == "AXList" && $0.subrole == "AXContentList" })
        guard !lists.isEmpty else { return nil }
        let focusPath = focusPath(root) ?? []
        let chosen = lists.max { commonPrefix($0, focusPath) < commonPrefix($1, focusPath) }!
        let list = node(at: chosen, in: root)
        let me = slackOwnName(root)
        let sentKeys = Set(sent.map(matchKey))
        var out: [Line] = []
        for row in list.children {
            let label = clean(row.name)
            if let r = label.range(of: " Press enter to select a date") {
                out.append(Line(speaker: nil, text: String(label[..<r.lowerBound])))
                continue
            }
            guard let colon = label.range(of: ": "), label.distance(from: label.startIndex, to: colon.lowerBound) <= 80
            else { continue }
            let sender = String(label[..<colon.lowerBound])
            guard let document = first(in: row, where: { $0.subrole == "AXDocument" }) else { continue }
            let text = slackText(document)
            guard !text.isEmpty else { continue }
            // The sidebar's own name decides; sent messages only when it isn't there.
            let mine = me.map { sender == $0 } ?? isSent(text, sentKeys)
            out.append(Line(speaker: mine ? .me : .them(sender), text: text))
        }
        return out
    }

    /// The writer's name: the sidebar's direct-message row "Name (you, …)".
    static func slackOwnName(_ root: ScreenAXNode) -> String? {
        guard let row = first(in: root, where: { $0.role == "AXRow" && $0.name.contains(" (you") }),
              let r = row.name.range(of: " (you") else { return nil }
        let name = clean(String(row.name[..<r.lowerBound]))
        return name.isEmpty ? nil : name
    }

    /// A Slack message's text: its static text in order, leaving out the header (everything up to and
    /// including the time link), reactions and action buttons.
    static func slackText(_ document: ScreenAXNode) -> String {
        var pieces: [String] = []
        func visit(_ n: ScreenAXNode) {
            switch n.role {
            case "AXButton", "AXImage", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXTextArea", "AXTextField":
                return
            default: break
            }
            if n.subrole == "AXApplicationGroup" { return }
            if n.role == "AXStaticText" {
                pieces.append(n.value)
                return
            }
            // A row holding the time link: what comes before it (name, badges) is the header.
            if let time = n.children.firstIndex(where: isSlackTimeLink) {
                n.children[(time + 1)...].forEach(visit)
                return
            }
            n.children.forEach(visit)
        }
        visit(document)
        // Separate elements are separate lines or words ("Peach-ade:" then "Large (L)"); a piece that
        // carries its own space ("@Jamie" then " see you") is joined as drawn.
        var text = ""
        for piece in pieces {
            if let a = text.last, let b = piece.first, !a.isWhitespace, !b.isWhitespace { text += " " }
            text += piece
        }
        return clean(text)
    }

    static func isSlackTimeLink(_ n: ScreenAXNode) -> Bool {
        guard n.role == "AXLink" else { return false }
        let name = n.name
        if name.range(of: #"^(Today|Yesterday|[A-Z][a-z]+day|[A-Z][a-z]+ \d{1,2}(st|nd|rd|th)?(, \d{4})?) at "#,
                      options: .regularExpression) != nil { return true }
        return n.staticTexts().count == 1 && isTimeStamp(n.staticTexts()[0])
    }

    // MARK: Claude

    /// Claude: messages are articles headed "You said: …" / "Claude responded: …" (the same rules as the
    /// voice conversation mode's `ChatTranscript`).
    /// With panes side by side, each with its own text box, only the pane of the focused box is read: the
    /// nearest of its ancestors that holds messages.
    static func claudeLines(_ root: ScreenAXNode, sent: [String]) -> [Line]? {
        let isArticle = { (n: ScreenAXNode) in n.subrole == "AXDocumentArticle" || n.role == "AXArticle" }
        var scope = root
        if let focus = focusPath(root) {
            for depth in stride(from: focus.count - 1, through: 0, by: -1) {
                let ancestor = node(at: Array(focus.prefix(depth)), in: root)
                // Text selected inside a message is focused too: the pane is above the message.
                if isArticle(ancestor) { continue }
                if first(in: ancestor, where: isArticle) != nil {
                    scope = ancestor
                    break
                }
            }
        }
        let timeless = withoutTimes(scope)
        let articles = paths(in: timeless, where: isArticle).map { node(at: $0, in: timeless) }
        guard !articles.isEmpty else { return nil }
        let sentKeys = Set(sent.map(matchKey))
        return articles.compactMap { article in
            // Each piece of text on a line of its own: a message's lines are often sibling texts, and
            // secrets are looked for line by line (`render`). Author as in voice conversation's
            // `ChatTranscript`.
            var heading: String?
            var pieces: [String] = []
            func visit(_ n: ScreenAXNode) {
                switch n.role {
                case "AXButton", "AXToolbar", "AXImage", "AXTextArea", "AXTextField", "AXMenu", "AXMenuButton",
                     "AXPopUpButton":
                    return
                default: break
                }
                if n.subrole == "AXTimeGroup" { return }
                if n.role == "AXHeading" {
                    if heading == nil { heading = n.staticTexts().joined() }
                    return
                }
                if n.role == "AXStaticText" {
                    let piece = clean(n.value)
                    if !piece.isEmpty { pieces.append(piece) }
                    return
                }
                n.children.forEach(visit)
            }
            article.children.forEach(visit)
            let text = pieces.joined(separator: "\n")
            guard !text.isEmpty else { return nil }
            let lower = heading?.lowercased() ?? ""
            let mine = lower.hasPrefix("you said") || lower.hasPrefix("you:") || lower.hasPrefix("you wrote")
                || (heading == nil && isSent(text, sentKeys))
            return Line(speaker: mine ? .me : .them(nil), text: text)
        }
    }

    /// The tree without the sent times beside each message ("4m ago", "Saturday, December 19, 2026 at
    /// 12:19 AM"): Claude shows them as plain text next to the time group.
    static func withoutTimes(_ n: ScreenAXNode) -> ScreenAXNode {
        var copy = n
        copy.children = n.children.filter { !($0.role == "AXStaticText" && isSentTime($0.value)) }.map(withoutTimes)
        return copy
    }

    static func isSentTime(_ s: String) -> Bool { ChatTranscript.isSentTime(s) }

    // MARK: Text for the prompt

    /// The lines as screen context text: newest first until `maxCharacters`, then oldest first, each
    /// message on one line after its speaker's label ("Me", the sender's name with `senderNames`, else
    /// "Them"), said once per run of one speaker (`speakerRuns`). Secrets and web addresses are taken out
    /// as for a screenshot; text already in the field (the draft) is left out. nil when nothing is left.
    /// `draftLines`: any line already in the field is left out, not only the writer's own messages (a
    /// web page can show the box's text again elsewhere).
    public static func render(_ lines: [Line], senderNames: Bool, maxCharacters: Int, fieldBefore: String = "",
                              fieldAfter: String = "", draftLines: Bool = false,
                              speakerRuns: Bool = PromptCacheSwitches.speakerRuns) -> ScreenPipelineResult? {
        guard maxCharacters > 0 else { return nil }
        let draft = ScreenTextPipeline.normalize(fieldBefore + " " + fieldAfter)
        struct Item { var speaker: String?; var text: String }
        var items: [Item] = []
        for line in lines {
            // Secrets are looked for paragraph by paragraph (as OCR does line by line), so one
            // code-like paragraph doesn't take a whole long message with it.
            let paragraphs = line.text.components(separatedBy: .newlines)
                .map(ScreenTextPipeline.collapseWhitespace)
                .filter { !$0.isEmpty }
                .compactMap(SecretFilter.sanitize)
            let collapsed = paragraphs.joined(separator: " ")
            guard collapsed.count >= ScreenTextPipeline.minLineCharacters else { continue }
            let text = URLShape.removingURLs(collapsed)
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            let key = ScreenTextPipeline.normalize(text)
            if key.count >= 3, draft.contains(key), line.speaker != nil, line.speaker == .me { continue }
            if draftLines, key.count >= 12, draft.contains(key) { continue }
            let speaker: String? = switch line.speaker {
            case nil: nil
            case .me: ChatSides.meLabel
            case .them(let name): senderNames ? (name.flatMap { $0.isEmpty ? nil : $0 } ?? ChatSides.themLabel)
                                              : ChatSides.themLabel
            }
            items.append(Item(speaker: speaker, text: text))
        }
        // Newest first within the budget (a label costs its length too).
        var start = items.count
        var used = 0
        while start > 0 {
            let item = items[start - 1]
            let cost = item.text.count + (item.speaker.map { $0.count + 2 } ?? 0) + (used == 0 ? 0 : 1)
            if used + cost > maxCharacters { break }
            used += cost
            start -= 1
        }
        if start == items.count, var newest = items.last {
            // The newest message alone is over the budget (a long answer with code): its end.
            let room = maxCharacters - (newest.speaker.map { $0.count + 2 } ?? 0)
            guard room > 0 else { return nil }
            var tail = String(newest.text.suffix(room))
            if tail.count < newest.text.count, let space = tail.firstIndex(of: " ") {
                tail = String(tail[tail.index(after: space)...])
            }
            newest.text = tail
            items[items.count - 1] = newest
            start = items.count - 1
        }
        let chosen = items[start...]
        guard !chosen.isEmpty else { return nil }
        var out: [String] = []
        var lastSpeaker: String?
        var labeled = 0
        for item in chosen {
            guard let speaker = item.speaker else { out.append(item.text); continue }
            labeled += 1
            out.append(speakerRuns && lastSpeaker == speaker ? item.text : speaker + ": " + item.text)
            lastSpeaker = speaker
        }
        var result = ScreenPipelineResult(text: out.joined(separator: "\n"),
                                          signature: ScreenTextPipeline.signature(of: out))
        result.lineCount = out.count
        result.sideLabeled = labeled
        return result
    }

    // MARK: Helpers

    /// Whitespace collapsed; direction marks (Messages puts U+200E before names and "Read") taken out.
    static func clean(_ s: String) -> String {
        let marks: Set<Character> = ["\u{200E}", "\u{200F}", "\u{202A}", "\u{202C}", "\u{FEFF}"]
        return ScreenTextPipeline.collapseWhitespace(String(s.filter { !marks.contains($0) }))
    }

    /// `text` is one of the writer's sent messages. Text with no letters or digits (an emoji, "!")
    /// never matches: anyone could have sent it.
    static func isSent(_ text: String, _ sentKeys: Set<String>) -> Bool {
        let key = matchKey(text)
        return !key.isEmpty && sentKeys.contains(key)
    }

    /// Letters and digits only, lowercased: for matching sent messages.
    public static func matchKey(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    static func isTimeStamp(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespaces)
            .range(of: #"^(Today |Yesterday )?\d{1,2}:\d{2}(\s?[AaPp][Mm])?$"#, options: .regularExpression) != nil
    }

    /// The path to the focused node: the box being typed in when it is marked, else whatever the app
    /// reports focused (selected text in a message, say).
    static func focusPath(_ root: ScreenAXNode) -> [Int]? {
        let focused = paths(in: root, where: \.focused)
        let boxes: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox"]
        return focused.first { boxes.contains(node(at: $0, in: root).role) } ?? focused.first
    }

    static func first(in n: ScreenAXNode, where match: (ScreenAXNode) -> Bool) -> ScreenAXNode? {
        if match(n) { return n }
        for c in n.children { if let f = first(in: c, where: match) { return f } }
        return nil
    }

    /// Child-index paths to every node matching, in tree order (a match's own descendants are skipped).
    static func paths(in root: ScreenAXNode, where match: (ScreenAXNode) -> Bool) -> [[Int]] {
        var out: [[Int]] = []
        func walk(_ n: ScreenAXNode, _ path: [Int]) {
            if match(n) { out.append(path); return }
            for (i, c) in n.children.enumerated() { walk(c, path + [i]) }
        }
        walk(root, [])
        return out
    }

    static func node(at path: [Int], in root: ScreenAXNode) -> ScreenAXNode {
        path.reduce(root) { $0.children[$1] }
    }

    static func commonPrefix(_ a: [Int], _ b: [Int]) -> Int {
        zip(a, b).prefix { $0 == $1 }.count
    }
}
