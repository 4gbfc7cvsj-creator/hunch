import Foundation
import HunchCore
import Testing
@testable import HunchHistory

/// Learned words per conversation: words and saved sentences remember the (hashed) conversation they
/// were typed in; the gate tries this conversation's words first and the app's fill the rest; the bias
/// leans a little toward them.
private let day: TimeInterval = 86_400
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func record(_ m: inout VocabularyModel, _ word: String, app: String = "msg", conversation: String?,
                    times: Int = 4) {
    for i in 0..<times {
        m.recordPositive(text: word, credit: 1, contextKey: nil, fieldKey: UInt32(i), now: t0 + Double(i) * day,
                         appKey: app, conversation: conversation)
    }
}

@Suite struct ConversationWordsTests {
    @Test func recordsPerConversationAndTrims() {
        var m = VocabularyModel()
        record(&m, "Wheniwork", conversation: "a", times: 2)
        record(&m, "Wheniwork", conversation: nil, times: 1)
        let e = m.entries["wheniwork"]!
        #expect(e.conversations.count == 1)
        #expect(e.conversations["a"]! > 1.9)
        for n in 0..<12 {
            m.recordPositive(text: "Wheniwork", credit: 0.1, contextKey: nil, fieldKey: 1, now: t0 + 4 * day,
                             appKey: "msg", conversation: "c\(n)")
        }
        #expect(m.entries["wheniwork"]!.conversations.count == VocabEntry.maxConversations)
        #expect(m.entries["wheniwork"]!.conversations["a"] != nil)   // the strongest stays
    }

    @Test func oldEntriesDecodeWithoutConversations() throws {
        let json = #"{"entries":{"foo":{"text":"Foo","positive":3,"lastSeen":0}}}"#
        let m = try JSONDecoder().decode(VocabularyModel.self, from: Data(json.utf8))
        #expect(m.entries["foo"]?.conversations == [:])
        let s = try JSONDecoder().decode(StyleSnippet.self,
                                         from: Data(#"{"id":"1","text":"Hi there","createdAt":0}"#.utf8))
        #expect(s.conversation == nil)
    }

    @Test func conversationsRoundTripAndMerge() throws {
        var m = VocabularyModel()
        record(&m, "Wheniwork", conversation: "a")
        m.style.add(text: "Put it in wheniwork.", at: t0, appKey: "msg", conversation: "a")
        let back = try JSONDecoder().decode(VocabularyModel.self, from: JSONEncoder().encode(m))
        #expect(back.entries["wheniwork"]?.conversations.keys.sorted() == ["a"])
        #expect(back.style.snippets.first?.conversation == "a")

        var x = m.entries["wheniwork"]!
        var y = x
        y.conversations = ["b": 1]
        x.merge(y)
        #expect(Set(x.conversations.keys) == ["a", "b"])
    }

    @Test func biasLeansTowardThisConversationsWords() {
        var m = VocabularyModel()
        record(&m, "Zorblax", conversation: "a")
        record(&m, "Zorbit", conversation: "b")
        let b = BiasBuilder(model: m, now: t0 + 4 * day)
        func weight(_ word: String, _ conversation: String?) -> Float {
            b.bias(for: "hey zor", strength: 1, appKey: "msg", conversation: conversation).entries
                .first { $0.text == word }?.weight ?? 0
        }
        #expect(weight("Zorblax", nil) == weight("Zorbit", nil))
        #expect(weight("Zorblax", "a") > weight("Zorbit", "a"))
        #expect(weight("Zorbit", "a") == weight("Zorbit", nil))   // others keep today's weight
        #expect(weight("Zorblax", "a") <= 1)
        // A word typed here counts here even when most of its use was in another app.
        var n = VocabularyModel()
        record(&n, "Zorblax", app: "mail", conversation: nil, times: 6)
        record(&n, "Zorblax", app: "msg", conversation: "a", times: 1)
        let c = BiasBuilder(model: n, now: t0 + 6 * day)
        let here = c.bias(for: "hey zor", strength: 1, appKey: "msg", conversation: "a").entries.first?.weight ?? 0
        let app = c.bias(for: "hey zor", strength: 1, appKey: "msg").entries.first?.weight ?? 0
        #expect(here > app)
    }

    @Test func placeFactorCases() {
        #expect(BiasBuilder.placeFactor(apps: ["m": 1], conversations: ["a": 1], appKey: "m", conversation: "a")
                == BiasBuilder.conversationLean)
        #expect(BiasBuilder.placeFactor(apps: ["m": 1], conversations: ["a": 1], appKey: "m", conversation: "b") == 1)
        #expect(BiasBuilder.placeFactor(apps: ["d": 1], conversations: ["a": 1], appKey: "m", conversation: nil) == 0)
    }
}

/// The gate through `HistoryService`: this conversation's words first, the app's to fill.
@Suite struct ConversationGateTests {
    /// Two learned words in one app, typed in different conversations, each with a saved sentence on the
    /// same topic as the screen (shift, schedule), so both pass the topic match.
    private func service() throws -> HistoryService {
        var m = VocabularyModel()
        record(&m, "Wheniwork", conversation: "work")
        record(&m, "Lakehouse", conversation: "friend")
        m.style.add(text: "I put the shift schedule in wheniwork already.", at: t0, appKey: "msg", conversation: "work")
        m.style.add(text: "The lakehouse shift schedule is up for the weekend.", at: t0, appKey: "msg",
                    conversation: "friend")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gt-conv-\(UUID().uuidString)/h.bin")
        let store = EncryptedHistoryStore(url: url, keys: InMemoryKeyProvider())
        try store.save(m)
        return HistoryService(store: store, saveDelay: .seconds(3600))
    }

    private let screen = "Can you swap my shift? The schedule for next week is out."

    @Test func thisConversationsWordsComeFirst() async throws {
        let svc = try service()
        let now = t0 + 4 * day
        let picks = await svc.gatedVocabulary(before: "Sure, ", screen: screen, appKey: "msg", conversation: "work",
                                              now: now)
        #expect(picks.map(\.text) == ["Wheniwork", "Lakehouse"])
        #expect(picks.map(\.inConversation) == [true, false])
        #expect(picks[0].reason.hasSuffix("this chat"))
        #expect(!picks[1].reason.contains("this chat"))

        let one = await svc.gatedVocabulary(before: "Sure, ", screen: screen, appKey: "msg", conversation: "friend",
                                            limit: 1, now: now)
        #expect(one.map(\.text) == ["Lakehouse"])
    }

    @Test func newOrNoConversationUsesTheAppPool() async throws {
        let svc = try service()
        let now = t0 + 4 * day
        let none = await svc.gatedVocabulary(before: "Sure, ", screen: screen, appKey: "msg", now: now)
        let fresh = await svc.gatedVocabulary(before: "Sure, ", screen: screen, appKey: "msg", conversation: "new",
                                              now: now)
        #expect(Set(none.map(\.text)) == ["Wheniwork", "Lakehouse"])
        #expect(none.allSatisfy { !$0.inConversation })
        #expect(fresh.map(\.text) == none.map(\.text))
    }

    @Test func offTopicChatWordsStayOut() async throws {
        // Still gated: in its own conversation a word needs a lead-in or topic match, never always-on.
        let svc = try service()
        let picks = await svc.gatedVocabulary(before: "Sure, ", screen: "Did you see the game last night?",
                                              appKey: "msg", conversation: "work", now: t0 + 4 * day)
        #expect(picks.isEmpty)
    }
}
