import HunchCore
import Testing
@testable import HunchPrompt

/// The conversation on screen sent as real chat turns (experimental wording `chat-prefill-turns1`).
@Suite struct ConversationTurnsTests {
    private func text(_ screen: String) -> String {
        ChatPrefillFramer(.turns1).frame(
            PromptInput(before: "Sounds good, I'll move the", after: "", surface: .chat, screenContext: screen),
            profile: gemmaInstruct, budget: 4096, counter: ScalarCounter()).segments.map(\.text).joined()
    }

    @Test func splitsAtLabelsAndKeepsUnlabeledLinesWithTheirMessage() throws {
        let c = try #require(ScreenConversation("Sidebar\nNoah: can we push standup?\nsay to ten\nMe: sure\nMe: works for me\nNoah: great"))
        #expect(c.before == "Sidebar")
        #expect(c.messages == [.init(mine: false, text: "Noah: can we push standup?\nsay to ten"),
                               .init(mine: true, text: "sure\nworks for me"), .init(mine: false, text: "Noah: great")])
        #expect(ScreenConversation("Noah: can we push standup?") == nil)
        #expect(ScreenConversation("Me:") == nil)
    }

    @Test func myMessagesBecomeModelTurnsAndTheCaretTextStaysLast() throws {
        let markers = try #require(gemmaInstruct.markers)
        let t = text("Noah: can we push standup?\nMe: sure\nNoah: to ten?")
        #expect(t.contains(markers.turnClose + markers.assistantOpen + "sure" + markers.turnClose + markers.userOpen + "Noah: to ten?"))
        #expect(t.hasSuffix("Sounds good, I'll move"))
        // Turns alternate even when my message is the newest one.
        #expect(text("Noah: hi\nMe: sure").contains("sure" + markers.turnClose + markers.userOpen))
    }

    @Test func withoutMyMessagesThePromptIsTheDefaultOne() {
        let input = PromptInput(before: "Sounds", after: "", surface: .chat, screenContext: "Noah: hi")
        let a = ChatPrefillFramer(.turns1).frame(input, profile: gemmaInstruct, budget: 4096, counter: ScalarCounter())
        let b = ChatPrefillFramer(.i1g1).frame(input, profile: gemmaInstruct, budget: 4096, counter: ScalarCounter())
        #expect(a.segments.map(\.text) == b.segments.map(\.text))
    }
}
