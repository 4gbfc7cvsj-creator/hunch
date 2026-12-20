import Foundation
import Testing
@testable import HunchScreen

// Trees shaped like the real apps' Accessibility trees (read on macOS 27, 2026-12-18), with stand-in
// names and text.

private func N(_ role: String, sub subrole: String = "", label: String = "", title: String = "", value: String = "",
               focused: Bool = false, _ children: [ScreenAXNode] = []) -> ScreenAXNode {
    ScreenAXNode(role: role, subrole: subrole, title: title, label: label, value: value, focused: focused,
                 children: children)
}

private func text(_ s: String) -> ScreenAXNode { N("AXStaticText", value: s) }

private func bubble(_ label: String, _ body: String?) -> ScreenAXNode {
    N("AXGroup", label: label, [N("AXGroup", label: label, body.map { [N("AXTextArea", value: $0)] } ?? [])])
}

private func messagesWindow(_ transcript: [ScreenAXNode]) -> ScreenAXNode {
    N("AXWindow", sub: "AXStandardWindow", title: "Alex Morgan", [
        N("AXGroup", sub: "iOSContentGroup", [
            N("AXGroup", [N("AXGroup", label: "Conversations", [text("Alex Morgan, see you soon, 9:44 PM")])]),
            N("AXGroup", [
                N("AXGroup", label: "Messages", transcript),
                N("AXGroup", [N("AXTextField", label: "Message", value: "my draft", focused: true)]),
            ]),
        ]),
    ])
}

@Test func messagesReadsBubblesWithSenders() throws {
    let root = messagesWindow([
        N("AXGroup", [text("Today 9:34 PM")]),
        bubble("Alex Morgan, we ran out of lemon syrup , 9:34 PM", "we ran out of lemon syrup "),
        bubble("Your iMessage, could you pause the lemon drinks? i can bring more tomorrow, 9:42 PM", nil),
        bubble("Your iMessage, Reply Preview, could you pause the lemon drinks?, 9:42 PM", nil),
        N("AXGroup", [N("AXButton", label: "1 Reply")]),
        N("AXGroup", [text("\u{200E}Read 9:43 PM")]),
        bubble("Alex Morgan, Reply…, ok done, 9:44 PM", "ok done"),
    ])
    let lines = try #require(AXChatScreen.lines(.messages, root: root))
    #expect(lines == [AXChatScreen.Line]([
        .init(speaker: nil, text: "Today 9:34 PM"),
        .init(speaker: .them("Alex Morgan"), text: "we ran out of lemon syrup"),
        .init(speaker: .me, text: "could you pause the lemon drinks? i can bring more tomorrow"),
        .init(speaker: .them("Alex Morgan"), text: "ok done"),
    ]))
    // The conversation list and the draft are not read.
    #expect(!lines.contains { $0.text.contains("see you soon") || $0.text.contains("my draft") })
}

@Test func messagesLinesAsVoiceConversationMessages() {
    let lines: [AXChatScreen.Line] = [
        .init(speaker: nil, text: "Today 9:34 PM"),
        .init(speaker: .them("Alex Morgan"), text: "we ran out of lemon syrup"),
        .init(speaker: .me, text: "could you pause the lemon drinks?"),
    ]
    let messages = AXChatScreen.chatMessages(lines)
    #expect(messages.map(\.author) == [.them, .me])
    #expect(messages.map(\.text) == ["we ran out of lemon syrup", "could you pause the lemon drinks?"])
    #expect(messages[0].key == "text:we ran out of lemon syrup")
    #expect(AXChatScreen.readsVoiceConversation(.messages) && AXChatScreen.readsVoiceConversation(.slack))
    #expect(!AXChatScreen.readsVoiceConversation(.claude) && !AXChatScreen.readsVoiceConversation(.mail))
}

@Test func messagesWithoutTranscriptFallsBack() {
    #expect(AXChatScreen.lines(.messages, root: N("AXWindow", [N("AXGroup", label: "Conversations")])) == nil)
}

private func slackRow(_ label: String, sender: String?, time: String, _ body: [ScreenAXNode]) -> ScreenAXNode {
    var header: [ScreenAXNode] = []
    if let sender { header += [N("AXButton", label: sender), text("APP"), text("  ")] }
    header.append(N("AXLink", label: "Today at \(time):04 PM", [text(time + " PM")]))
    return N("AXGroup", label: label, [
        N("AXGroup", sub: "AXDocument", [
            N("AXGroup", header + body + [
                N("AXGroup", sub: "AXApplicationGroup", label: "Reactions", [N("AXCheckBox", label: "1 reaction")]),
            ]),
        ]),
    ])
}

private func slackWindow(lists: [ScreenAXNode], focusInList: Int) -> ScreenAXNode {
    var panes: [ScreenAXNode] = []
    for (i, list) in lists.enumerated() {
        var pane = [list]
        if i == focusInList { pane.append(N("AXTextArea", label: "Message to general", focused: true)) }
        panes.append(N("AXGroup", pane))
    }
    return N("AXWindow", [
        N("AXOutline", label: "Channels and direct messages", [
            N("AXRow", sub: "AXOutlineRow", label: "Jamie Fox (away)"),
            N("AXRow", sub: "AXOutlineRow", label: "Alex Morgan (you, away, notifications snoozed)"),
        ]),
    ] + panes)
}

@Test func slackReadsRowsAndKnowsTheWriter() throws {
    let list = N("AXList", sub: "AXContentList", label: "general (channel)", [
        N("AXGroup", label: "Today Press enter to select a date to jump to.", [N("AXPopUpButton", label: "Jump to date")]),
        slackRow("Jamie Fox: @Bot how do I make peach tea. 6:05 PM. 1 reaction.", sender: "Jamie Fox", time: "6:05",
                 [N("AXGroup", [N("AXLink", label: "@Bot", [text("@Bot")]), text(" how do I make peach tea")])]),
        // A follow-up: no name on screen, the label still has it.
        slackRow("Jamie Fox: also iced? 6:06 PM.", sender: nil, time: "6:06", [N("AXGroup", [text("also iced?")])]),
        slackRow("Alex Morgan: the recipe card is faster. 6:35 PM.", sender: "Alex Morgan", time: "6:35",
                 [N("AXGroup", [text("the recipe card is faster.")])]),
    ])
    let lines = try #require(AXChatScreen.lines(.slack, root: slackWindow(lists: [list], focusInList: 0)))
    #expect(lines == [AXChatScreen.Line]([
        .init(speaker: nil, text: "Today"),
        .init(speaker: .them("Jamie Fox"), text: "@Bot how do I make peach tea"),
        .init(speaker: .them("Jamie Fox"), text: "also iced?"),
        .init(speaker: .me, text: "the recipe card is faster."),
    ]))
}

@Test func slackReadsTheListBesideTheTextBox() throws {
    let channel = N("AXList", sub: "AXContentList", [
        slackRow("Jamie Fox: channel message. 6:05 PM.", sender: "Jamie Fox", time: "6:05", [text("channel message")]),
    ])
    let thread = N("AXList", sub: "AXContentList", [
        slackRow("Jamie Fox: thread reply. 6:07 PM.", sender: "Jamie Fox", time: "6:07", [text("thread reply")]),
    ])
    let lines = try #require(AXChatScreen.lines(.slack, root: slackWindow(lists: [channel, thread], focusInList: 1)))
    #expect(lines.map(\.text) == ["thread reply"])
}

@Test func claudeReadsArticles() throws {
    let root = N("AXWindow", [
        N("AXGroup", sub: "AXDocumentArticle", [N("AXHeading", [text("You said: ")]), text("What is a haiku?")]),
        N("AXGroup", sub: "AXDocumentArticle", [N("AXHeading", [text("Claude responded: ")]), text("A short poem.")]),
    ])
    let lines = try #require(AXChatScreen.lines(.claude, root: root))
    #expect(lines == [AXChatScreen.Line]([.init(speaker: .me, text: "What is a haiku?"), .init(speaker: .them(nil), text: "A short poem.")]))
}

@Test func claudeReadsOnlyThePaneBeingTypedIn() throws {
    func pane(_ mine: String, _ reply: String, focused: Bool) -> ScreenAXNode {
        N("AXGroup", [
            N("AXGroup", [
                N("AXGroup", sub: "AXDocumentArticle", [N("AXHeading", [text("You said: ")]), text(mine)]),
                N("AXGroup", sub: "AXDocumentArticle", [N("AXHeading", [text("Claude responded: ")]), text(reply)]),
            ]),
            N("AXGroup", [N("AXTextArea", label: "Write your prompt", focused: focused)]),
        ])
    }
    let root = N("AXWindow", [pane("left question", "left answer", focused: false),
                              pane("right question", "right answer", focused: true)])
    let lines = try #require(AXChatScreen.lines(.claude, root: root))
    #expect(lines.map(\.text) == ["right question", "right answer"])
}

@Test func renderLabelsRunsAndKeepsNewestWithinBudget() throws {
    let lines: [AXChatScreen.Line] = [
        .init(speaker: nil, text: "Today"),
        .init(speaker: .them("Jamie Fox"), text: "first"),
        .init(speaker: .them("Jamie Fox"), text: "second"),
        .init(speaker: .me, text: "mine"),
        .init(speaker: .them("Jamie Fox"), text: "see https://example.com/x later"),
    ]
    let all = try #require(AXChatScreen.render(lines, senderNames: true, maxCharacters: 1000, speakerRuns: true))
    #expect(all.text == "Today\nJamie Fox: first\nsecond\nMe: mine\nJamie Fox: see later")
    let them = try #require(AXChatScreen.render(lines, senderNames: false, maxCharacters: 1000, speakerRuns: false))
    #expect(them.text.hasPrefix("Today\nThem: first\nThem: second"))
    // Only the newest lines that fit.
    let small = try #require(AXChatScreen.render(lines, senderNames: true, maxCharacters: 30, speakerRuns: true))
    #expect(small.text == "Me: mine\nJamie Fox: see later")
}

@Test func renderLeavesOutTheDraft() throws {
    let lines: [AXChatScreen.Line] = [.init(speaker: .them("Jamie Fox"), text: "hi"),
                                      .init(speaker: .me, text: "on my way now")]
    let r = try #require(AXChatScreen.render(lines, senderNames: true, maxCharacters: 1000, fieldBefore: "on my way now"))
    #expect(r.text == "Jamie Fox: hi")
}

@Test func listedAppsAndBrowserTabs() {
    #expect(AXChatScreen.kind(bundleID: "com.apple.MobileSMS", enabled: true) == .messages)
    #expect(AXChatScreen.kind(bundleID: "com.tinyspeck.slackmacgap", enabled: true) == .slack)
    #expect(AXChatScreen.kind(bundleID: "com.anthropic.claudefordesktop", enabled: true) == .claude)
    // The desktop apps report their site like a browser tab.
    #expect(AXChatScreen.kind(bundleID: "com.anthropic.claudefordesktop", urlHost: "claude.ai", enabled: true) == .claude)
    #expect(AXChatScreen.kind(bundleID: "com.tinyspeck.slackmacgap", urlHost: "app.slack.com", enabled: true) == .slack)
    #expect(AXChatScreen.kind(bundleID: "com.hnc.Discord", enabled: true) == nil)
    // A site in a browser gets the general page reader.
    #expect(AXChatScreen.kind(bundleID: "com.google.Chrome", urlHost: "app.slack.com", enabled: true) == .web)
    #expect(AXChatScreen.kind(bundleID: "com.apple.MobileSMS", enabled: false) == nil)
}

@Test func claudeLeavesOutSentTimes() throws {
    let root = N("AXWindow", [
        N("AXGroup", sub: "AXDocumentArticle", [
            N("AXGroup", [N("AXHeading", [text("Claude responded: ")]), N("AXGroup", [text("All set.")])]),
            N("AXGroup", sub: "AXTimeGroup", [text("4m ago")]),
            text("Saturday, December 19, 2026 at 12:19 AM"),
            text("Saturday, December 19, 2026"),
            text("Dec 18, 11:18 PM"),
            text("Claude reacted with thumbs up"),
            N("AXToolbar", label: "Message actions"),
        ]),
    ])
    let lines = try #require(AXChatScreen.lines(.claude, root: root))
    #expect(lines.map(\.text) == ["All set."])
}

@Test func renderKeepsAMessageWhenOneParagraphLooksSecret() throws {
    let lines: [AXChatScreen.Line] = [
        .init(speaker: .them(nil), text: "Here is the plan.\nYour code is 482913 for verification.\nThen we test typing."),
    ]
    let r = try #require(AXChatScreen.render(lines, senderNames: false, maxCharacters: 1000, speakerRuns: true))
    #expect(r.text == "Them: Here is the plan. Then we test typing.")
}

@Test func slackSenderNameWinsOverSentMatch() throws {
    // Someone else answers with the same "ok" the writer sent earlier: still theirs.
    let list = N("AXList", sub: "AXContentList", label: "general (channel)", [
        slackRow("Jamie Fox: ok 6:05 PM.", sender: "Jamie Fox", time: "6:05", [N("AXGroup", [text("ok")])]),
        slackRow("Alex Morgan: ok 6:06 PM.", sender: "Alex Morgan", time: "6:06", [N("AXGroup", [text("ok")])]),
    ])
    let lines = AXChatScreen.lines(.slack, root: slackWindow(lists: [list], focusInList: 0), sent: ["ok"])
    #expect(lines?.map(\.speaker) == [.them("Jamie Fox"), .me])
}

@Test func emojiOnlyTextNeverMatchesSent() {
    #expect(!AXChatScreen.isSent("👍", Set(["👍", "!"].map(AXChatScreen.matchKey))))
    #expect(AXChatScreen.isSent("See you then!", Set(["see you then"].map(AXChatScreen.matchKey))))
}

@Test func renderKeepsTheEndOfANewestMessageOverBudget() throws {
    let long = (1...400).map { "word\($0)" }.joined(separator: " ")
    let lines: [AXChatScreen.Line] = [.init(speaker: .them(nil), text: "earlier"), .init(speaker: .them(nil), text: long)]
    let r = try #require(AXChatScreen.render(lines, senderNames: false, maxCharacters: 200, speakerRuns: true))
    #expect(r.text.hasPrefix("Them: "))
    #expect(r.text.hasSuffix("word400"))
    #expect(r.text.count <= 200)
    #expect(!r.text.contains("earlier"))
}

@Test func claudeReadsThePaneOfTheBoxWhenTextInAMessageIsFocused() throws {
    func article(_ heading: String, _ body: String, focused: Bool = false) -> ScreenAXNode {
        N("AXGroup", sub: "AXDocumentArticle", [
            N("AXGroup", [N("AXHeading", [text(heading)]), N("AXGroup", [N("AXGroup", focused: focused, [text(body)])])]),
        ])
    }
    let root = N("AXWindow", [
        N("AXGroup", [
            article("Claude responded: ", "Left pane reply.", focused: true),
            N("AXTextArea", label: "Write your prompt to Claude"),
        ]),
        N("AXGroup", [
            article("You said: ", "Right pane question"),
            article("Claude responded: ", "Right pane reply."),
            N("AXTextArea", label: "Write your reply to Claude", focused: true),
        ]),
    ])
    let lines = try #require(AXChatScreen.lines(.claude, root: root))
    #expect(lines.map(\.text) == ["Right pane question", "Right pane reply."])
    // Only the selected text is focused: its pane, not just its message.
    var left = root
    left.children[1].children[2].focused = false
    #expect(try #require(AXChatScreen.lines(.claude, root: left)).map(\.text) == ["Left pane reply."])
}

@Test func sentTimeLeavesSentencesAlone() {
    #expect(!AXChatScreen.isSentTime("May 5 works for me"))
    #expect(!AXChatScreen.isSentTime("Today we ship it"))
    #expect(AXChatScreen.isSentTime("Today at 12:12 AM"))
    #expect(AXChatScreen.isSentTime("Friday, December 18, 2026"))
}
