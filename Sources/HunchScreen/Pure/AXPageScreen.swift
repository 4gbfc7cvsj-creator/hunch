import Foundation

/// Screen context read through Accessibility outside chat apps (docs/features/ax-screen-context.md):
/// Mail's reply window and web pages. Lines come oldest (top) first, like `AXChatScreen`'s.
public enum AXPageScreen {
    typealias Line = AXChatScreen.Line

    /// Below this much text a page counts as unreadable (a canvas editor, a page still loading), so a
    /// screenshot is read instead.
    static let minPageCharacters = 40
    /// Mail: the start of the email being answered (its newest part; older replies are quoted below).
    static let mailMaxCharacters = 3_000

    // MARK: Mail

    /// Mail's reply window: the subject (the window title) and the quoted email, from its "On …, …
    /// wrote:" line on. The writer's own text above it is the field. nil without a message body (the
    /// main window); empty for a new message with nothing quoted.
    static func mailLines(_ root: ScreenAXNode) -> [Line]? {
        guard let body = AXChatScreen.first(in: root, where: { $0.role == "AXWebArea" && $0.name == "message body" })
        else { return nil }
        let paragraphs = blocks(body, skip: { _ in false })
        guard let start = paragraphs.firstIndex(where: isQuoteHeader) else { return [] }
        var out: [Line] = []
        let subject = AXChatScreen.clean(root.title)
        if !subject.isEmpty { out.append(Line(speaker: nil, text: "Subject: " + subject)) }
        var used = 0
        for text in paragraphs[start...] {
            guard used + text.count <= mailMaxCharacters else { break }
            used += text.count
            out.append(Line(speaker: nil, text: text))
        }
        return out
    }

    /// "On Dec 18, 2026, at 4:07 PM, Jamie Fox <…> wrote:", or a forwarded message's start.
    static func isQuoteHeader(_ s: String) -> Bool {
        (s.hasPrefix("On ") && s.hasSuffix("wrote:")) || s.hasPrefix("Begin forwarded message")
            || s.hasPrefix("---------- Forwarded message")
    }

    // MARK: Web pages

    /// Page parts that are not its content.
    static let chromeLandmarks: Set<String> = [
        "AXLandmarkNavigation", "AXLandmarkBanner", "AXLandmarkComplementary", "AXLandmarkContentInfo",
        "AXLandmarkSearch",
    ]

    /// A web page: its text in reading order, leaving out menus, banners, side panels and footers (unless
    /// the box being typed in is in one), controls and images. Headings "<Name> said:" (ChatGPT) start
    /// that speaker's messages. Only the text above the box is kept (the part nearest it is what the
    /// prompt keeps), or below it when there is next to nothing above. nil without a page.
    static func webLines(_ root: ScreenAXNode) -> [Line]? {
        let focus = AXChatScreen.focusPath(root)
        let areas = AXChatScreen.paths(in: root, where: { $0.role == "AXWebArea" })
        guard let areaPath = areas.first(where: { a in focus.map { $0.starts(with: a) } ?? false }) ?? areas.first
        else { return nil }
        var area = AXChatScreen.node(at: areaPath, in: root)
        var focusInArea = focus.flatMap { $0.starts(with: areaPath) ? Array($0.dropFirst(areaPath.count)) : nil }
        // The page's main part when the box is in it (or there's no box on the page and one main part):
        // pages put lists and menus outside any landmark too (Gmail's labels).
        let mains = AXChatScreen.paths(in: area, where: { $0.subrole == "AXLandmarkMain" })
        if let main = focusInArea.map({ f in mains.first { f.starts(with: $0) } })
            ?? (mains.count == 1 ? mains.first : nil) {
            area = AXChatScreen.node(at: main, in: area)
            focusInArea = focusInArea.map { Array($0.dropFirst(main.count)) }
        }

        // Mark where the box is: lines read before it are above it.
        var before: [Line] = [], after: [Line] = []
        var passedBox = false
        var speaker: Line.Speaker?
        func emit(_ text: String) {
            let line = Line(speaker: speaker, text: text)
            if passedBox { after.append(line) } else { before.append(line) }
        }
        func visit(_ n: ScreenAXNode, _ path: [Int]) {
            if let focusInArea, path == focusInArea { passedBox = true; return }
            let onFocus = focusInArea.map { $0.starts(with: path) } ?? false
            if !onFocus, skipped(n) { return }
            if n.role == "AXHeading" {
                let text = AXChatScreen.clean(n.staticTexts().joined(separator: " "))
                if let said = saidHeading(text) {
                    speaker = said
                } else if !text.isEmpty {
                    speaker = nil
                    emit(text)
                }
                return
            }
            // A block's inline run (text, bold, links) is one line; other children are lines of their own.
            var run: [String] = []
            func flush() {
                let text = joined(run)
                if !text.isEmpty { emit(text) }
                run = []
            }
            for (i, c) in n.children.enumerated() {
                let childPath = path + [i]
                let childOnFocus = focusInArea.map { $0.starts(with: childPath) } ?? false
                if !childOnFocus, isInline(c) {
                    if !skipped(c) { run += inlineTexts(c) }
                } else {
                    flush()
                    visit(c, childPath)
                }
            }
            flush()
        }
        visit(area, [])
        let size = { (lines: [Line]) in lines.reduce(0) { $0 + $1.text.count } }
        let lines = size(before) >= minPageCharacters || after.isEmpty ? before : after
        return size(lines) >= minPageCharacters ? lines : nil
    }

    /// "You said:" (the writer) or "ChatGPT said:" (them, by name).
    static func saidHeading(_ text: String) -> Line.Speaker? {
        guard text.hasSuffix(" said:"), text.count <= 46 else { return nil }
        let name = String(text.dropLast(" said:".count)).trimmingCharacters(in: .whitespaces)
        return name.lowercased() == "you" ? .me : .them(name.isEmpty ? nil : name)
    }

    static func skipped(_ n: ScreenAXNode) -> Bool {
        switch n.role {
        case "AXButton", "AXPopUpButton", "AXMenuButton", "AXCheckBox", "AXRadioButton", "AXImage", "AXTextArea",
             "AXTextField", "AXComboBox", "AXToolbar", "AXMenu", "AXMenuBar", "AXSlider", "AXListMarker",
             "AXIncrementor", "AXDisclosureTriangle", "AXProgressIndicator":
            return true
        default:
            if n.role == "AXLink", n.name.hasPrefix("Skip to") { return true }
            return chromeLandmarks.contains(n.subrole) || n.subrole == "AXTimeGroup"
                || n.subrole == "AXApplicationStatus" || n.subrole == "AXApplicationAlert"
        }
    }

    /// Text that flows within a line: static text, and styled spans or links holding only such text.
    static func isInline(_ n: ScreenAXNode) -> Bool {
        if n.role == "AXStaticText" { return true }
        guard n.role == "AXLink" || n.subrole.hasSuffix("StyleGroup"), !n.children.isEmpty else { return false }
        return n.children.allSatisfy(isInline)
    }

    static func inlineTexts(_ n: ScreenAXNode) -> [String] {
        n.role == "AXStaticText" ? [n.value] : n.children.flatMap(inlineTexts)
    }

    /// Pieces drawn side by side: a space between them unless one carries its own.
    static func joined(_ pieces: [String]) -> String {
        var text = ""
        for piece in pieces {
            if let a = text.last, let b = piece.first, !a.isWhitespace, !b.isWhitespace,
               !",.;:!?)".contains(b), !"(".contains(a) { text += " " }
            text += piece
        }
        return AXChatScreen.clean(text)
    }

    /// `n`'s text as lines, one per block (for Mail's body, which has no controls to leave out).
    static func blocks(_ n: ScreenAXNode, skip: (ScreenAXNode) -> Bool) -> [String] {
        var out: [String] = []
        var run: [String] = []
        func flush() {
            let text = joined(run)
            if !text.isEmpty { out.append(text) }
            run = []
        }
        for c in n.children where !skip(c) {
            if isInline(c) { run += inlineTexts(c) } else { flush(); out += blocks(c, skip: skip) }
        }
        flush()
        return out
    }
}
