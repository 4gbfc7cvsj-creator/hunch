import Testing
@testable import HunchScreen

private func N(_ role: String, sub subrole: String = "", label: String = "", title: String = "", value: String = "",
               focused: Bool = false, _ children: [ScreenAXNode] = []) -> ScreenAXNode {
    ScreenAXNode(role: role, subrole: subrole, title: title, label: label, value: value, focused: focused,
                 children: children)
}

private func text(_ s: String) -> ScreenAXNode { N("AXStaticText", value: s) }

@Test func mailReadsTheQuotedEmailAndSubject() throws {
    let root = N("AXWindow", title: "Re: Lemon syrup order", [
        N("AXGroup", [N("AXTextField", label: "To:")]),
        N("AXScrollArea", [N("AXWebArea", label: "message body", [
            N("AXGroup", [text("Sounds good,")]),
            N("AXGroup", [text("On Dec 18, 2026, at 4:07 PM, Jamie Fox <jamie@example.com> wrote:")]),
            N("AXGroup", [text("Hi Alex,"), text("Can you send the "), N("AXGroup", sub: "AXStrongStyleGroup", [text("new")]),
                          text(" order by Friday?")]),
            N("AXList", sub: "AXContentList", [N("AXGroup", [text("1. Lemon syrup")])]),
        ])]),
    ])
    let lines = try #require(AXChatScreen.lines(.mail, root: root))
    #expect(lines.map(\.text) == [
        "Subject: Re: Lemon syrup order",
        "On Dec 18, 2026, at 4:07 PM, Jamie Fox <jamie@example.com> wrote:",
        "Hi Alex, Can you send the new order by Friday?",
        "1. Lemon syrup",
    ])
    #expect(lines.allSatisfy { $0.speaker == nil })
}

@Test func mailMainWindowFallsBack() {
    #expect(AXChatScreen.lines(.mail, root: N("AXWindow", [N("AXTable", label: "messages")])) == nil)
}

@Test func mailNewMessageHasNothingToRead() throws {
    let root = N("AXWindow", title: "New Message", [N("AXWebArea", label: "message body", [N("AXGroup", [text("Hi")])])])
    #expect(try #require(AXChatScreen.lines(.mail, root: root)).isEmpty)
}

private func page(_ main: [ScreenAXNode], box: Bool = true) -> ScreenAXNode {
    N("AXWindow", [
        N("AXToolbar", [N("AXTextField", label: "smart search field")]),
        N("AXWebArea", label: "Inbox", [
            N("AXLink", label: "Skip to content", [text("Skip to content")]),
            N("AXGroup", sub: "AXLandmarkNavigation", [text("Inbox"), text("Starred")]),
            N("AXGroup", [text("Labels"), text("Invoices")]),
            N("AXGroup", sub: "AXLandmarkMain", main + (box ? [N("AXTextArea", label: "Message Body", focused: true)] : [])),
            N("AXGroup", sub: "AXLandmarkComplementary", [text("Side panel")]),
        ]),
    ])
}

@Test func webReadsTheMainPartAboveTheBox() throws {
    let root = page([
        N("AXHeading", [text("Lemon syrup order")]),
        N("AXButton", label: "Print all"),
        N("AXGroup", [N("AXCell", [text("Jamie Fox")]), N("AXGroup", [text("Can you send the "),
                       N("AXLink", label: "order", [text("order")]), text(" by Friday?")])]),
    ])
    let lines = try #require(AXChatScreen.lines(.web, root: root))
    #expect(lines.map(\.text) == ["Lemon syrup order", "Jamie Fox", "Can you send the order by Friday?"])
}

@Test func webTakesSpeakersFromSaidHeadings() throws {
    let root = page([
        N("AXHeading", [text("You said:")]),
        N("AXGroup", [text("Which indicator looks best for recording?")]),
        N("AXButton", label: "Copy message"),
        N("AXHeading", [text("ChatGPT said:")]),
        N("AXGroup", [text("I'd lean toward the soft dome.")]),
        N("AXList", sub: "AXContentList", [N("AXGroup", [N("AXListMarker"), N("AXGroup", [text("Soft dome: subtle.")])])]),
    ])
    let lines = try #require(AXChatScreen.lines(.web, root: root))
    #expect(lines == [AXChatScreen.Line]([
        .init(speaker: .me, text: "Which indicator looks best for recording?"),
        .init(speaker: .them("ChatGPT"), text: "I'd lean toward the soft dome."),
        .init(speaker: .them("ChatGPT"), text: "Soft dome: subtle."),
    ]))
}

@Test func webWithTooLittleTextFallsBack() {
    #expect(AXChatScreen.lines(.web, root: page([text("Loading")])) == nil)
}

@Test func webReadsBelowTheBoxWhenNothingIsAbove() throws {
    let root = N("AXWindow", [N("AXWebArea", [
        N("AXTextArea", label: "Add a comment", focused: true),
        N("AXGroup", [text("Jamie Fox: the soft dome version reads best on a dark background.")]),
    ])])
    #expect(try #require(AXChatScreen.lines(.web, root: root)).map(\.text)
        == ["Jamie Fox: the soft dome version reads best on a dark background."])
}

@Test func webOnlyInBrowserTabs() {
    #expect(AXChatScreen.kind(bundleID: "com.apple.Safari", urlHost: "mail.example.com", enabled: true) == .web)
    #expect(AXChatScreen.kind(bundleID: "com.apple.Safari", urlHost: nil, enabled: true) == nil)
    #expect(AXChatScreen.kind(bundleID: "com.apple.mail", enabled: true) == .mail)
    #expect(!AXChatScreen.watchesChanges(.web, bundleID: "com.apple.Safari"))
    #expect(AXChatScreen.watchesChanges(.web, bundleID: "com.openai.codex"))
}

@Test func renderLeavesOutPageTextAlreadyInTheBox() throws {
    let lines: [AXChatScreen.Line] = [.init(speaker: nil, text: "Can you send the order by Friday?"),
                                      .init(speaker: nil, text: "Thanks for the quick reply, see you")]
    let r = try #require(AXChatScreen.render(lines, senderNames: false, maxCharacters: 1000,
                                             fieldBefore: "Thanks for the quick reply, see you", draftLines: true))
    #expect(r.text == "Can you send the order by Friday?")
}
