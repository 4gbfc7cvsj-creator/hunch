import Foundation

// Reading a chat window's messages from its Accessibility tree (pure): the app turns the window into
// `ChatAXNode`s. Shared by screen context (docs/features/ax-screen-context.md) and the voice
// conversation mode (docs/features/voice-conversation.md).

/// One Accessibility element of a chat window, as much of it as reading messages needs.
public struct ChatAXNode: Sendable, Equatable {
    public var role: String
    public var subrole: String
    public var title: String
    public var label: String
    public var value: String
    public var domID: String
    public var domClasses: [String]
    public var children: [ChatAXNode]

    public init(role: String, subrole: String = "", title: String = "", label: String = "", value: String = "",
                domID: String = "", domClasses: [String] = [], children: [ChatAXNode] = []) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.value = value
        self.domID = domID
        self.domClasses = domClasses
        self.children = children
    }
}

public enum ChatAuthor: String, Sendable, Equatable {
    case me, them
}

/// A message of the chat on screen.
public struct ChatMessage: Sendable, Equatable {
    public var author: ChatAuthor
    /// The text as shown (code blocks and tables included).
    public var text: String
    /// The text to read aloud: code blocks and tables become a short note.
    public var spoken: String
    /// The app's own id for the message where it has one, else empty.
    public var id: String

    public init(author: ChatAuthor, text: String, spoken: String, id: String = "") {
        self.author = author
        self.text = text
        self.spoken = spoken
        self.id = id
    }

    /// What identifies the message across reads: the app's id, else its text.
    public var key: String { id.isEmpty ? "text:" + text : "id:" + id }
}

/// Reads the messages of a chat window. Web chats (Claude, ChatGPT) mark each message as an article
/// ("Message 12"), with a heading that names who wrote it ("You said: …", "Claude responded: …").
public enum ChatTranscript {
    /// The messages on screen, oldest first. `sent` are texts Hunch sent in this conversation: a
    /// message that holds one of them is the user's, and so is every other message under the same
    /// name (chat apps such as Discord head each message with the sender's name and time, not "You").
    public static func messages(in root: ChatAXNode, sent: [String] = []) -> [ChatMessage] {
        var found: [ChatAXNode] = []
        collectArticles(root, into: &found)
        let sentKeys = sent.map(normalized).filter { !$0.isEmpty }
        func isSent(_ text: String) -> Bool {
            let key = normalized(text)
            return sentKeys.contains { $0 == key || ($0.count >= 8 && key.contains($0)) }
        }
        let read: [(reader: TextReader, article: ChatAXNode)] = found.compactMap { article in
            var reader = TextReader()
            reader.read(article)
            return reader.text.isEmpty ? nil : (reader, article)
        }
        // The names the user's sent messages were shown under.
        var myNames = Set<String>()
        for (reader, _) in read where isSent(reader.text) {
            if let heading = reader.heading, let name = senderName(heading) { myNames.insert(name) }
        }
        return read.map { reader, article in
            let text = reader.text
            let author: ChatAuthor
            if let heading = reader.heading?.lowercased(),
               heading.hasPrefix("you said") || heading.hasPrefix("you:") || heading.hasPrefix("you wrote") {
                author = .me
            } else if isSent(text) {
                author = .me
            } else if let heading = reader.heading, let name = senderName(heading), myNames.contains(name) {
                author = .me
            } else {
                author = .them
            }
            return ChatMessage(author: author, text: text, spoken: reader.spoken, id: firstDOMID(article, depth: 3) ?? "")
        }
    }

    /// The sender's name from a message heading such as "Alex Morgan 11:12 AM" or "Alex Morgan
    /// Yesterday at 9:03 PM"; nil for screen-reader labels ("Claude responded:").
    static func senderName(_ heading: String) -> String? {
        let h = heading.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.hasSuffix(":") else { return nil }
        let name = h.replacingOccurrences(
            of: #"\s*(—\s*)?((Today|Yesterday) at )?(\d{1,2}/\d{1,2}/\d{2,4},? ?)?\d{1,2}:\d{2}\s?[AP]M$"#,
            with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name == h ? nil : name
    }

    /// Buttons and labels a chat draws inside a message that aren't what was said: a hover toolbar,
    /// "Add Reaction", an emoji's short code.
    static func isMessageChrome(_ n: ChatAXNode) -> Bool {
        if n.role == "AXCheckBox" { return true }  // a reaction count
        if (n.role == "AXGroup" || n.subrole == "AXApplicationGroup"), n.title == "Message Actions" { return true }
        if n.role == "AXStaticText" {
            let v = n.value.trimmingCharacters(in: .whitespaces)
            return v == "Add Reaction" || v == "Click to react" || v == "Add to Favorites"
                || v.range(of: #"^:[A-Za-z0-9_+-]+:$"#, options: .regularExpression) != nil
        }
        return false
    }

    /// A message's sent time or reaction shown as text: "4m ago", "just now", "Saturday, December 19,
    /// 2026", "Dec 18, 11:18 PM", "Claude reacted with thumbs up". Shared with screen context.
    public static func isSentTime(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.range(of: #"^(just now|\d+\s?(s|m|h|d|w|min|mins|hr|hrs)( ago)?|yesterday)$"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
            // "Saturday, December 19, 2026", "Dec 18, 11:18 PM", "Today at 12:12 AM", with or without a time.
            || t.range(of: #"^(([A-Z][a-z]+day, )?[A-Z][a-z]+\.? \d{1,2}(, \d{4})?|Today|Yesterday)(,? (at )?\d{1,2}:\d{2}\s?[AP]M)?$"#,
                       options: .regularExpression) != nil
            || t.range(of: #"^\d{1,2}:\d{2}\s?[AP]M$"#, options: .regularExpression) != nil
            // A reaction under a message: "Claude reacted with thumbs up".
            || t.range(of: #"^\S.{0,60} reacted with .{1,40}$"#, options: .regularExpression) != nil
    }

    /// The app is still writing a reply: a Stop button shows ("Stop response", "Stop generating").
    public static func isResponding(_ root: ChatAXNode) -> Bool {
        func walk(_ n: ChatAXNode) -> Bool {
            if n.role == "AXButton" {
                let name = (n.title.isEmpty ? n.label : n.title).lowercased()
                if name == "stop" || name.hasPrefix("stop response") || name.hasPrefix("stop generating")
                    || name.hasPrefix("stop streaming") || name.hasPrefix("stop responding") { return true }
            }
            return n.children.contains(where: walk)
        }
        return walk(root)
    }

    static func isArticle(_ n: ChatAXNode) -> Bool {
        n.subrole == "AXDocumentArticle" || n.role == "AXArticle"
    }

    private static func collectArticles(_ n: ChatAXNode, into out: inout [ChatAXNode]) {
        if isArticle(n) {
            out.append(n)
            return
        }
        for c in n.children { collectArticles(c, into: &out) }
    }

    private static func firstDOMID(_ n: ChatAXNode, depth: Int) -> String? {
        // React's own ids ("_r_4vo_") change when a message is drawn again; keep ones with more to them.
        if !n.domID.isEmpty, n.domID.count > 12 { return n.domID }
        guard depth > 0 else { return nil }
        for c in n.children { if let id = firstDOMID(c, depth: depth - 1) { return id } }
        return nil
    }

    static func normalized(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Code: a block of preformatted text (classes from common highlighters and chat apps).
    static func isCodeBlock(_ n: ChatAXNode) -> Bool {
        n.domClasses.contains { c in
            let c = c.lowercased()
            return c.contains("code-block") || c.contains("codeblock") || c.hasPrefix("language-")
                || c == "hljs" || c.hasPrefix("prism") || c == "shiki" || c == "pre"
        }
    }

    /// Gathers an article's text: each paragraph on its own line, inline pieces (links, bold) joined.
    struct TextReader {
        var lines: [String] = []
        var spokenLines: [String] = []
        var heading: String?
        private var current = ""

        var text: String { lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
        var spoken: String { SpokenText.clean(spokenLines.joined(separator: "\n")) }

        mutating func read(_ article: ChatAXNode) {
            visit(article, top: true)
            flush()
        }

        private mutating func flush() {
            let line = current.trimmingCharacters(in: .whitespacesAndNewlines)
            current = ""
            guard !line.isEmpty else { return }
            lines.append(line)
            spokenLines.append(line)
        }

        private mutating func append(_ piece: String) {
            // Pieces from separate elements ("in progress" + "Branch…") get a space between words.
            if let a = current.last, let b = piece.first, a.isLetter || a.isNumber, b.isLetter || b.isNumber {
                current += " "
            }
            current += piece
        }

        private mutating func visit(_ n: ChatAXNode, top: Bool = false, inline: Bool = false) {
            switch n.role {
            case "AXButton", "AXToolbar", "AXImage", "AXTextArea", "AXTextField", "AXMenu", "AXMenuButton", "AXPopUpButton":
                return
            default: break
            }
            if ChatTranscript.isMessageChrome(n) { return }
            // The time a message was sent, and the full date beside it.
            if n.subrole == "AXTimeGroup" { return }
            if n.children.contains(where: { $0.subrole == "AXTimeGroup" }),
               n.children.allSatisfy({ $0.subrole == "AXTimeGroup" || $0.role == "AXStaticText" }) { return }
            // A screen-reader-only label ("You said: …") names the author; it isn't the message.
            if n.role == "AXHeading", heading == nil {
                // Discord's heading holds the name, the time and the full date as separate texts; its
                // title reads "Name 11:12 AM".
                heading = n.title.isEmpty ? Self.plain(n) : n.title
                return
            }
            if !top, ChatTranscript.isArticle(n) { return }
            if ChatTranscript.isCodeBlock(n) {
                flush()
                let code = Self.plain(n)
                guard !code.isEmpty else { return }
                lines.append(code)
                if spokenLines.last != SpokenText.codeSkipped { spokenLines.append(SpokenText.codeSkipped) }
                return
            }
            if n.role == "AXTable" {
                flush()
                let table = Self.plain(n)
                guard !table.isEmpty else { return }
                lines.append(table)
                spokenLines.append(SpokenText.tableSkipped)
                return
            }
            if n.role == "AXStaticText" {
                // Claude shows the sent time beside a message as plain text, not only in a time group.
                if !ChatTranscript.isSentTime(n.value) { append(n.value) }
                return
            }
            // An element beside text (a link, bold words) continues the line; others are blocks.
            if !inline { flush() }
            let mixed = n.children.contains { $0.role == "AXStaticText" }
            for c in n.children { visit(c, inline: mixed || inline) }
            if !inline { flush() }
        }

        /// All the text under a node, pieces joined as they are drawn.
        static func plain(_ n: ChatAXNode) -> String {
            var out = ""
            func walk(_ n: ChatAXNode) {
                if n.role == "AXStaticText" { out += n.value }
                for c in n.children { walk(c) }
            }
            walk(n)
            return out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

/// Text made ready for a speech voice.
public enum SpokenText {
    public static let codeSkipped = "Code skipped."
    public static let tableSkipped = "Table skipped."

    public static func clean(_ text: String) -> String {
        var lines: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // Markdown leftovers: headings, bullets, emphasis and inline code marks.
            while let first = line.first, "#>".contains(first) { line.removeFirst() }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") { line.removeFirst(2) }
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            line = line.replacingOccurrences(of: #"https?://\S+"#, with: "link", options: .regularExpression)
            line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // A line that ends without punctuation would run into the next one.
            if let last = line.last, !".!?:;…".contains(last) { line += "." }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}
