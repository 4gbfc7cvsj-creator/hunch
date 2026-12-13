import Foundation
import Testing
@testable import HunchCore

@Suite struct PromptDebugLogTests {
    @Test func lineHasCountsAndBlocksButNoText() {
        let line = PromptDebugLog.line(promptTokens: 2_100, budget: 7_680, decoded: 40, reused: 2_060,
                                       syncMilliseconds: 31.24, framingMilliseconds: 2.5, prewarm: false,
                                       blocks: [("instruction: Below is", 12), ("screen: On screen", 1_500), ("text", 588)])
        #expect(line == "tokens=2100/7680 decoded=40 reused=2060 syncMs=31.2 framingMs=2.5 blocks: "
                + "instruction: Below is=12 | screen: On screen=1500 | text=588")
        #expect(PromptDebugLog.line(promptTokens: 1, budget: 2, decoded: 1, reused: 0, syncMilliseconds: 0,
                                    framingMilliseconds: 0, prewarm: true, blocks: []).hasPrefix("prewarm "))
    }
}

@Suite struct PromptDebugLogScreenChangeTests {
    @Test func sameNewAndNone() {
        #expect(PromptDebugLog.screenChange(old: nil, new: nil) == "screen=none")
        #expect(PromptDebugLog.screenChange(old: nil, new: "a") == "screen=new")
        #expect(PromptDebugLog.screenChange(old: "a\nb", new: "a\nb") == "screen=same")
    }

    @Test func tailChangeReportsFirstChangedLineAndChar() {
        let note = PromptDebugLog.screenChange(old: "title\none\ntwo", new: "title\none\ntwo!\nthree")
        #expect(note == "screen=line 2/4 (was 3) char 13/20 scroll=-")
    }

    @Test func scrollIsDetected() {
        let note = PromptDebugLog.screenChange(old: "a\nb\nc\nd", new: "c\nd\ne")
        #expect(note == "screen=line 0/3 (was 4) char 0/5 scroll=2")
    }

    @Test func planNotes() {
        #expect(PromptDebugLog.planNote(ReusePlan(action: .appendOnly(keep: 5), tokensToDecode: 1)) == "plan=append keep=5")
        #expect(PromptDebugLog.planNote(ReusePlan(action: .coldPrefill, tokensToDecode: 9)) == "plan=cold")
        #expect(PromptDebugLog.planNote(ReusePlan(action: .removeAndShift(keep: 3, drop: 4, matched: 70, skip: 1),
                                                  tokensToDecode: 2)) == "plan=shift keep=3 drop=4 matched=70 skip=1")
    }
}

@Suite struct FieldCacheSizingTests {
    @Test func budgetGivesSlotsPerModel() {
        // Cache bytes per token: Gemma 4 E4B 56 KiB, E2B 18 KiB, Qwen3 1.7B 112 KiB.
        let large = PromptCacheSwitches.fieldCacheLargeBytes
        #expect(PromptCacheSwitches.fieldCacheSizing(bytesPerToken: 57_344, budgetBytes: large).slots == 3)
        #expect(PromptCacheSwitches.fieldCacheSizing(bytesPerToken: 18_432, budgetBytes: large).slots == 8)
        #expect(PromptCacheSwitches.fieldCacheSizing(bytesPerToken: 114_688, budgetBytes: large).slots == 1)
        #expect(PromptCacheSwitches.fieldCacheSizing(bytesPerToken: 1 << 20, budgetBytes: large) == (0, 0))
        #expect(PromptCacheSwitches.fieldCacheSizing(bytesPerToken: 0, budgetBytes: large) == (0, 0))
        #expect(PromptCacheSwitches.fieldCacheSizing(bytesPerToken: 18_432, budgetBytes: 0) == (0, 0))
        for budget in [large, PromptCacheSwitches.fieldCacheStandardBytes] {
            for perToken in [18_432, 57_344, 114_688] {
                let s = PromptCacheSwitches.fieldCacheSizing(bytesPerToken: perToken, budgetBytes: budget)
                #expect(s.extraTokens * perToken <= budget)
            }
        }
    }

    @Test func standardBudgetFitsOneE4BPrompt() {
        let standard = PromptCacheSwitches.fieldCacheStandardBytes
        #expect(PromptCacheSwitches.fieldCacheSizing(bytesPerToken: 18_432, budgetBytes: standard).slots == 3)
        #expect(PromptCacheSwitches.fieldCacheSizing(bytesPerToken: 57_344, budgetBytes: standard).slots == 1)
        #expect(PromptCacheSwitches.fieldCacheSizing(bytesPerToken: 114_688, budgetBytes: standard) == (0, 0))
        // 60 MB would leave E4B a few tokens short of a slot.
        #expect(PromptCacheSwitches.fieldCacheSizing(bytesPerToken: 57_344, budgetBytes: 60 << 20) == (0, 0))
    }

    @Test func budgetByTier() {
        #expect(PromptCacheSwitches.fieldCacheBudget(standardOrLarger: false, large: false) == 0)
        #expect(PromptCacheSwitches.fieldCacheBudget(standardOrLarger: true, large: false) == 64 << 20)
        #expect(PromptCacheSwitches.fieldCacheBudget(standardOrLarger: true, large: true) == 200 << 20)
    }

    @Test func keptNotes() {
        #expect(PromptDebugLog.keptNote(.none) == "")
        #expect(PromptDebugLog.keptNote(.swapped(gain: 812)) == " kept=swap gain=812")
        #expect(PromptDebugLog.keptNote(.saved) == " kept=saved")
    }
}

@Suite struct RuntimeOptionsKeptPromptTests {
    @Test func keptPromptChoiceIsNeverSaved() throws {
        var options = RuntimeOptions()
        options.fieldPromptCacheBytes = 0
        let data = try JSONEncoder().encode(options)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("fieldPromptCacheBytes"))
        let decoded = try JSONDecoder().decode(RuntimeOptions.self, from: data)
        #expect(decoded.fieldPromptCacheBytes == PromptCacheSwitches.fieldCacheLargeBytes)
        #expect(decoded.contextTokens == options.contextTokens && decoded.maxSequences == options.maxSequences)
    }
}
