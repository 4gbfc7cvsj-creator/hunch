import Testing
@testable import HunchCore

/// "Allow chat shorthand" stands down where the conversation is formal (thread tone or Formal style).
@Suite struct ShorthandGateTests {
    @Test func settingOffStaysOff() {
        #expect(ShorthandGate.decide(settingAllows: false, threadTone: .casual, pickedStyleID: "casual") == .settingOff)
        #expect(ShorthandGate.decide(settingAllows: false, threadTone: nil, pickedStyleID: nil) == .settingOff)
    }

    @Test func casualOrUnclearThreadKeepsShorthand() {
        #expect(ShorthandGate.decide(settingAllows: true, threadTone: nil, pickedStyleID: nil) == .allowed)
        #expect(ShorthandGate.decide(settingAllows: true, threadTone: .casual, pickedStyleID: nil) == .allowed)
    }

    @Test func formalThreadFixesShorthand() {
        let outcome = ShorthandGate.decide(settingAllows: true, threadTone: .formal, pickedStyleID: nil)
        #expect(outcome == .formalThread)
        #expect(!outcome.leavesShorthand)
        #expect(ShorthandGate.consoleLine(outcome) != nil)
    }

    @Test func pickedStyleWinsOverThread() {
        #expect(ShorthandGate.decide(settingAllows: true, threadTone: .casual, pickedStyleID: "formal") == .formalStyle)
        #expect(ShorthandGate.decide(settingAllows: true, threadTone: .formal, pickedStyleID: "casual") == .allowed)
    }

    @Test func otherStylesFollowTheThread() {
        #expect(ShorthandGate.decide(settingAllows: true, threadTone: .formal, pickedStyleID: "custom-1") == .formalThread)
        #expect(ShorthandGate.decide(settingAllows: true, threadTone: nil, pickedStyleID: "custom-1") == .allowed)
    }

    @Test func builtInIDsMatch() {
        #expect(SuggestionStyle.builtIn(id: "formal") != nil)
        #expect(SuggestionStyle.builtIn(id: "casual") != nil)
        #expect(ShorthandGate.consoleLine(.allowed) == nil)
    }

    @Test func suggestionsSwapOnlyInAClearlyCasualChat() {
        #expect(ShorthandGate.suggestionsSwap(settingOn: true, isChat: true, threadTone: .casual, pickedStyleID: nil))
        #expect(ShorthandGate.suggestionsSwap(settingOn: true, isChat: true, threadTone: nil, pickedStyleID: "casual"))
        #expect(!ShorthandGate.suggestionsSwap(settingOn: true, isChat: true, threadTone: nil, pickedStyleID: nil))
        #expect(!ShorthandGate.suggestionsSwap(settingOn: false, isChat: true, threadTone: .casual, pickedStyleID: nil))
        #expect(!ShorthandGate.suggestionsSwap(settingOn: true, isChat: false, threadTone: .casual, pickedStyleID: nil))
        #expect(!ShorthandGate.suggestionsSwap(settingOn: true, isChat: true, threadTone: .casual, pickedStyleID: "formal"))
    }

    @Test func typingCountsExceptInAFormalConversation() {
        #expect(ShorthandGate.countsTyping(threadTone: .casual, pickedStyleID: nil))
        #expect(ShorthandGate.countsTyping(threadTone: nil, pickedStyleID: nil))
        #expect(!ShorthandGate.countsTyping(threadTone: .formal, pickedStyleID: nil))
        #expect(!ShorthandGate.countsTyping(threadTone: .casual, pickedStyleID: "formal"))
        #expect(ShorthandGate.countsTyping(threadTone: .formal, pickedStyleID: "casual"))
    }
}
