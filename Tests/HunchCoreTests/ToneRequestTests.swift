import Foundation
import Testing
@testable import HunchCore

/// How a request's tone is chosen (job 77): a picked style, else the conversation's tone, else the place's
/// tone. Writing habits and the place's notes always go; nothing replaces them.
@Suite struct ToneRequestTests {
    let app = AppIdentity(bundleID: "com.example.chat", pid: 7, localizedName: "Chat")
    let field = FieldID(pid: 7, elementHash: 1, generation: 1)

    func input(tone: String? = nil, notes: String? = nil, habits: String = "", thread: ThreadTone? = nil,
               style: SuggestionStyle? = nil) -> PromptInput {
        var policy = AppPolicy()
        policy.tone = tone
        policy.customInstructions = notes
        var settings = HunchSettings()
        settings.customInstructions = habits
        let context = TextContext(app: app, field: field, before: "Sounds good, I", after: "",
                                  metadata: FieldMetadata(surface: .chat), contentSignature: 0)
        return SuggestionRequestBuilder.make(id: RequestID(1), context: context, policy: policy, settings: settings,
                                             environment: RequestEnvironment(style: style, threadTone: thread)).input
    }

    @Test func placeToneThenNotes() {
        let i = input(tone: "Clear and professional.", notes: "Clients only.", habits: "British spelling.")
        #expect(i.appInstructions == "Clear and professional. Clients only.")
        #expect(i.globalInstructions == "British spelling.")
    }

    @Test func conversationToneWinsOverPlaceTone() {
        let i = input(tone: "Clear and professional.", notes: "Clients only.", thread: .casual)
        #expect(i.appInstructions == ThreadTone.casual.instruction + " Clients only.")
    }

    @Test func styleReplacesToneOnly() {
        let formal = SuggestionStyle.builtIn(id: "formal")!
        let i = input(tone: "Clear.", notes: "Clients only.", habits: "British spelling.", thread: .casual, style: formal)
        #expect(i.appInstructions == "Clients only.")
        #expect(i.globalInstructions == "British spelling.")
        #expect(i.styleInstructions == formal.instructions)
    }

    @Test func emptyToneSaysNothing() {
        #expect(input(tone: "  ").appInstructions == nil)
        #expect(input().appInstructions == nil)
    }

    @Test func stickyStylesKeepHashesOnly() throws {
        var s = StickyStyles()
        let key = try #require(ConversationKey.make(bundleID: "app", urlHost: nil, windowTitle: "Chat with Sam"))
        s.set("formal", for: key)
        #expect(s.style(for: key) == "formal")
        #expect(!s.entries.contains { $0.key.contains("Sam") })
        s.set(nil, for: key)
        #expect(s.style(for: key) == nil)
        #expect(ConversationKey.make(bundleID: "app", urlHost: nil, windowTitle: " ") == nil)
    }

    /// Generic window titles name no conversation: every Mail "New Message" or "Untitled" document would
    /// otherwise share one remembered tone and one sticky style (code-review-3 P1-1).
    @Test func genericTitlesGiveNoConversation() {
        for title in ["New Message", "Untitled", "Untitled 2", "Untitled 3 — Edited", "Untitled document - Google Docs",
                      "Inbox (3) - alex@example.com - Gmail", "Inbox", "New Tab", "Mail", "TextEdit"] {
            #expect(ConversationKey.make(bundleID: "com.apple.mail", urlHost: nil, windowTitle: title,
                                         appName: title == "TextEdit" ? "TextEdit" : "Mail") == nil, "\(title)")
        }
        for title in ["Re: Budget for Q3", "Chat with Sam", "Meeting notes", "Untitledness review", "Inboxing tips"] {
            #expect(ConversationKey.make(bundleID: "com.apple.mail", urlHost: nil, windowTitle: title,
                                         appName: "Mail") != nil, "\(title)")
        }
    }

    /// A mail thread keeps one key through replies and forwards; a browser chat keeps it through new
    /// messages (the unread count in the tab title).
    @Test func titlesLoseReplyPrefixesAndUnreadCounts() {
        func key(_ t: String) -> String? { ConversationKey.make(bundleID: "com.apple.mail", urlHost: nil, windowTitle: t) }
        let base = key("Budget for Q3")
        #expect(base != nil)
        for t in ["Re: Budget for Q3", "RE: Re: Fwd: Budget for Q3", "Fw: Budget for Q3", "Re[2]: Budget for Q3",
                  "AW: Budget for Q3", "(3) Budget for Q3", "(12+) Re: Budget for Q3", "  re:Budget for Q3 "] {
            #expect(key(t) == base, "\(t)")
        }
        #expect(key("Return policy") != key("policy"))   // only "re:" with the colon
        #expect(key("Re: ") == nil)
        #expect(key("(2) Inbox") == nil)                  // still generic once cleaned
    }

    @Test func twoNewMessageWindowsShareNoTone() {
        var cache = ThreadToneCache()
        let a = ConversationKey.make(bundleID: "com.apple.mail", urlHost: nil, windowTitle: "New Message", appName: "Mail")
        let b = ConversationKey.make(bundleID: "com.apple.mail", urlHost: nil, windowTitle: "New Message", appName: "Mail")
        #expect(a == nil && b == nil)
        // Callers then key by field, so the two windows never meet in the cache.
        _ = cache.reading(key: a ?? "field:1:1", screen: nil, surface: .email, writerName: nil)
        #expect(cache.reading(key: b ?? "field:1:2", screen: nil, surface: .email, writerName: nil).tone == nil)
    }

    @Test func stickyStylesDropOldest() {
        var s = StickyStyles()
        for n in 0...StickyStyles.limit { s.set("casual", for: "app|\(n)") }
        #expect(s.entries.count == StickyStyles.limit)
        #expect(s.style(for: "app|0") == nil)
        #expect(s.style(for: "app|\(StickyStyles.limit)") == "casual")
    }

    @Test func hintOnlyWhereChipWasClosed() {
        #expect(StyleKeysHint.shouldShow(shown: false, eligibleApp: true, stylesUsable: true, otherCardShowing: false))
        #expect(!StyleKeysHint.shouldShow(shown: true, eligibleApp: true, stylesUsable: true, otherCardShowing: false))
        #expect(!StyleKeysHint.shouldShow(shown: false, eligibleApp: false, stylesUsable: true, otherCardShowing: false))
        #expect(!StyleKeysHint.shouldShow(shown: false, eligibleApp: true, stylesUsable: true, otherCardShowing: true))
    }
}
