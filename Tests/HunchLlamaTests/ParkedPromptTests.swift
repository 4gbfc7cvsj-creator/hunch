// The parked prompt: two prompts keep their own cache by swapping sequence 0 with the parked
// sequence. Skipped when the models drive is not mounted.
import Foundation
import Testing
import HunchCore
@testable import HunchLlama

extension ModelIntegrationTests {
    @Test func parkedPromptKeepsBothCachesAcrossSwaps() async throws {
        let model = SharedModel.shared
        _ = try await model.ready()
        try await model.host.withSession(await model.nextID()) { s in
            let ls = try #require(s as? LlamaSession)
            #expect(ls.canParkPrompt)
            #expect(ls.maxParallelSequences == 4)
            let a = try s.tokenize([content("Dear Sam, thanks for the photos from the trip. The lake looked")], addBOS: true)
            let b = try s.tokenize([content("Fix the slips in my text: i realy think we shoud move the meeting")], addBOS: true)
            var buffer: [Float] = []
            _ = try s.syncPrompt(a, plan: cold)
            try s.logProbs(.primary, into: &buffer)
            let rowA = buffer

            // Swap in (nothing parked yet): an empty sequence 0, then B.
            try ls.swapParkedPrompt()
            #expect(ls.retainedPromptTokens.isEmpty)
            #expect(ls.parkedPromptTokens == a)
            _ = try s.syncPrompt(b, plan: cold)
            try s.logProbs(.primary, into: &buffer)
            let rowB = buffer

            // Back: A is whole, with its row; syncing it again decodes nothing.
            try ls.swapParkedPrompt()
            #expect(ls.retainedPromptTokens == a)
            #expect(ls.parkedPromptTokens == b)
            #expect(ls.memoryPosMax(.primary) == Int32(a.count - 1))
            let again = try s.syncPrompt(a, plan: ReusePlan(action: .appendOnly(keep: a.count), tokensToDecode: 0))
            #expect(again.decodedTokens == 0)
            try s.logProbs(.primary, into: &buffer)
            #expect(maxAbsDiff(buffer, rowA) < 1e-3)

            // A suggestion-like request: branches, then a longer A.
            try s.fork(.primary, into: [SeqID(1), SeqID(2)])
            try s.step([(SeqID(1), a[3]), (SeqID(2), a[4])])
            let longer = a + Array(b.suffix(3))
            let grown = try s.syncPrompt(longer, plan: ReusePlan(action: .appendOnly(keep: a.count), tokensToDecode: 3))
            #expect(grown.reusedTokens == a.count)

            // B is still parked intact: swapping it in reuses all of it.
            try ls.swapParkedPrompt()
            #expect(ls.retainedPromptTokens == b)
            #expect(ls.memoryPosMax(.primary) == Int32(b.count - 1))
            let reusedB = try s.syncPrompt(b, plan: ReusePlan(action: .appendOnly(keep: b.count), tokensToDecode: 0))
            #expect(reusedB.decodedTokens == 0)
            try s.logProbs(.primary, into: &buffer)
            #expect(maxAbsDiff(buffer, rowB) < 1e-3)
            // And generating on it works.
            try s.step([(.primary, b[2])])
            try ls.swapParkedPrompt()
            #expect(ls.retainedPromptTokens == longer)
            #expect(ls.parkedPromptTokens == b + [b[2]])
        }
    }

    @Test func parkedPromptGivesWayToALongPrompt() async throws {
        let model = SharedModel.shared
        _ = try await model.ready()
        try await model.host.withSession(await model.nextID()) { s in
            let ls = try #require(s as? LlamaSession)
            let short = try s.tokenize([content("Hello Anna, I hope your week has been")], addBOS: true)
            _ = try s.syncPrompt(short, plan: cold)
            try ls.swapParkedPrompt()
            #expect(ls.parkedPromptTokens == short)
            // Context 512 (more with kept field prompts): a prompt 42 short of it plus the parked one
            // leaves no room for branches.
            let long = try longPrompt(s, tokens: ls.contextCells - 42)
            _ = try s.syncPrompt(long, plan: cold)
            #expect(ls.parkedPromptTokens.isEmpty)
            #expect(ls.retainedPromptTokens == long)
            var buffer: [Float] = []
            try s.logProbs(.primary, into: &buffer)
            try ls.swapParkedPrompt()
            #expect(ls.retainedPromptTokens.isEmpty)
            #expect(ls.parkedPromptTokens == long)
            try ls.swapParkedPrompt()
            #expect(ls.retainedPromptTokens == long)
        }
    }

    /// With the writer's slot (`PromptCacheSwitches.writerOwnCache`, e.g. HUNCH_WRITER_OWN_CACHE=1),
    /// slots 0 and 1 each keep their prompt while the other one is swapped in and out.
    @Test func twoSlotsKeepTheirOwnPrompts() async throws {
        let model = SharedModel.shared
        _ = try await model.ready()
        try await model.host.withSession(await model.nextID()) { s in
            let ls = try #require(s as? LlamaSession)
            #expect(ls.parkSlots == PromptCacheSwitches.parkSlots)
            guard ls.parkSlots > 1 else { return }
            #expect(ls.maxParallelSequences == 4)
            let a = try s.tokenize([content("Dear Sam, thanks for the photos from the trip. The lake looked")], addBOS: true)
            let b = try s.tokenize([content("Fix the slips in my text: i realy think we shoud move the meeting")], addBOS: true)
            let c = try s.tokenize([content("Suggest three short replies to the last message in this chat")], addBOS: true)
            var buffer: [Float] = []
            _ = try s.syncPrompt(a, plan: cold)
            try s.logProbs(.primary, into: &buffer)
            let rowA = buffer
            // Rewrite pass in slot 0.
            try ls.swapParkedPrompt(slot: 0)
            _ = try s.syncPrompt(b, plan: cold)
            try s.logProbs(.primary, into: &buffer)
            try ls.swapParkedPrompt(slot: 0)
            // Writer in slot 1.
            try ls.swapParkedPrompt(slot: 1)
            #expect(ls.retainedPromptTokens.isEmpty)
            _ = try s.syncPrompt(c, plan: cold)
            try s.logProbs(.primary, into: &buffer)
            let rowC = buffer
            try ls.swapParkedPrompt(slot: 1)
            #expect(ls.retainedPromptTokens == a)
            #expect(ls.parkedPromptTokens(slot: 0) == b)
            #expect(ls.parkedPromptTokens(slot: 1) == c)
            // A suggestion sync keeps both parked prompts.
            let again = try s.syncPrompt(a, plan: ReusePlan(action: .appendOnly(keep: a.count), tokensToDecode: 0))
            #expect(again.decodedTokens == 0)
            try s.logProbs(.primary, into: &buffer)
            #expect(maxAbsDiff(buffer, rowA) < 1e-3)
            #expect(ls.parkedPromptTokens(slot: 0) == b)
            // The writer's prompt comes back whole, with its row.
            try ls.swapParkedPrompt(slot: 1)
            let reusedC = try s.syncPrompt(c, plan: ReusePlan(action: .appendOnly(keep: c.count), tokensToDecode: 0))
            #expect(reusedC.decodedTokens == 0)
            try s.logProbs(.primary, into: &buffer)
            #expect(maxAbsDiff(buffer, rowC) < 1e-3)
            try ls.swapParkedPrompt(slot: 1)
            #expect(ls.retainedPromptTokens == a)
        }
    }

    /// Kept field prompts (`PromptCacheSwitches.fieldCache`, on unless HUNCH_FIELD_PROMPT_CACHE=0): switching
    /// to another field keeps the first field's prompt; switching back swaps it in whole, with its row.
    @Test func keptPromptsComeBackForTheirField() async throws {
        let model = SharedModel.shared
        _ = try await model.ready()
        try await model.host.withSession(await model.nextID()) { s in
            let ls = try #require(s as? LlamaSession)
            #expect((ls.keptPromptSlots > 0) == PromptCacheSwitches.fieldCache)
            guard ls.keptPromptSlots > 0 else { return }
            #expect(ls.maxParallelSequences == 4)
            let mail = try longPrompt(s, tokens: 300)
            let chat = try s.tokenize([content("Messages with Sam. Sam: are we still on for dinner tonight? Me: yes, see you")], addBOS: true)
            var buffer: [Float] = []
            _ = ls.selectKeptPrompt(for: mail, key: 1)
            _ = try s.syncPrompt(mail, plan: cold)
            try s.logProbs(.primary, into: &buffer)
            let rowMail = buffer
            // To the chat: the mail prompt is kept before the chat prompt replaces it.
            #expect(ls.selectKeptPrompt(for: chat, key: 2) == .saved)
            #expect(ls.keptPromptTokens(key: 1) == mail)
            let plan = ReusePlan(action: .trimAndAppend(keep: 0), tokensToDecode: chat.count)
            _ = try s.syncPrompt(chat, plan: plan)
            try s.logProbs(.primary, into: &buffer)
            // Branches in the chat leave the kept prompt alone.
            try s.fork(.primary, into: [SeqID(1), SeqID(2)])
            try s.step([(SeqID(1), chat[3]), (SeqID(2), chat[4])])
            // Back to the mail: its prompt swaps in, nothing to decode, same row.
            guard case .swapped(let gain) = ls.selectKeptPrompt(for: mail, key: 1) else {
                Issue.record("mail prompt was not swapped back in")
                return
            }
            #expect(gain > 200)
            #expect(ls.retainedPromptTokens == mail)
            #expect(ls.keptPromptTokens(key: 2) == chat)
            let again = try s.syncPrompt(mail, plan: ReusePlan(action: .appendOnly(keep: mail.count), tokensToDecode: 0))
            #expect(again.decodedTokens == 0)
            try s.logProbs(.primary, into: &buffer)
            #expect(maxAbsDiff(buffer, rowMail) < 1e-3)
            // Same field again: nothing changes.
            #expect(ls.selectKeptPrompt(for: mail, key: 1) == .none)
            // And the chat comes back too.
            #expect(ls.selectKeptPrompt(for: chat, key: 2) != .none)
            #expect(ls.retainedPromptTokens == chat)
        }
    }
}
