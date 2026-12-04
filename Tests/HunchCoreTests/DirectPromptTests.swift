import Foundation
import Testing
@testable import HunchCore

@Suite struct DirectPromptTriggerTests {
    @Test func promptAfterPrefixAnywhereOnTheLine() {
        let match = DirectPromptTrigger.detect(before: "Notes: $\\ summarize this", prefixes: ["$\\"])
        #expect(match == DirectPromptMatch(modelIndex: 0, prompt: "summarize this", span: "$\\ summarize this"))
    }

    @Test func prefixAloneIsAnEmptyPrompt() {
        #expect(DirectPromptTrigger.detect(before: "hi $\\", prefixes: ["$\\"])
                == DirectPromptMatch(modelIndex: 0, prompt: "", span: "$\\"))
        #expect(DirectPromptTrigger.detect(before: "hi $\\   ", prefixes: ["$\\"])?.span == "$\\   ")
        #expect(DirectPromptTrigger.detect(before: "no prefix here", prefixes: ["$\\"]) == nil)
    }

    @Test func onlyTheCaretLineCounts() {
        #expect(DirectPromptTrigger.detect(before: "$\\ old prompt\nnew line", prefixes: ["$\\"]) == nil)
        let match = DirectPromptTrigger.detect(before: "first\n$\\ translate hi", prefixes: ["$\\"])
        #expect(match?.prompt == "translate hi")
    }

    @Test func nearestPrefixWins() {
        let match = DirectPromptTrigger.detect(before: "$c\\ one $d\\ two", prefixes: ["$c\\", "$d\\"])
        #expect(match?.modelIndex == 1)
        #expect(match?.prompt == "two")
        #expect(match?.span == "$d\\ two")
    }

    @Test func longerPrefixEndingInTheSamePlaceWins() {
        let prefixes = ["\\", "$\\"]
        let match = DirectPromptTrigger.detect(before: "x $\\ question", prefixes: prefixes)
        #expect(match?.modelIndex == 1)
        #expect(match?.span == "$\\ question")
    }

    @Test func emptyOrSpacedPrefixesNeverTrigger() {
        #expect(DirectPromptTrigger.detect(before: "anything", prefixes: [""]) == nil)
        #expect(DirectPromptTrigger.detect(before: "a b c", prefixes: ["a b"]) == nil)
    }

    @Test func tooLongPromptIsNotOne() {
        let long = String(repeating: "word ", count: 600)
        #expect(DirectPromptTrigger.detect(before: "$\\ " + long, prefixes: ["$\\"]) == nil)
    }

    @Test func prefixProblems() {
        #expect(DirectPromptTrigger.problem(with: "$\\", others: []) == nil)
        #expect(DirectPromptTrigger.problem(with: "", others: []) == nil)
        #expect(DirectPromptTrigger.problem(with: "a b", others: []) != nil)
        #expect(DirectPromptTrigger.problem(with: "ask", others: []) != nil)
        #expect(DirectPromptTrigger.problem(with: "$\\", others: ["$\\"]) != nil)
    }
}

@Suite struct DirectPromptLineTests {
    @Test func aPrefixInAnEarlierCRLFParagraphDoesNotTrigger() {
        // "\r\n" is one Character in Swift (review N4).
        #expect(DirectPromptTrigger.detect(before: "ask $\\ this\r\nnew paragraph", prefixes: ["$\\"]) == nil)
        #expect(DirectPromptTrigger.detect(before: "old\r\n$\\ this", prefixes: ["$\\"])?.prompt == "this")
        #expect(DirectPromptTrigger.detect(before: "a $\\ b\u{2028}c", prefixes: ["$\\"]) == nil)
    }
}

@Suite struct OnlineUseTests {
    private let local = EndpointConfig(baseURL: URL(string: "http://127.0.0.1:11434/v1")!, model: "m")
    private let remote = EndpointConfig(baseURL: URL(string: "https://api.anthropic.com/v1")!, model: "m",
                                        api: .chatCompletions, allowNonLoopback: true, provider: .anthropic)

    @Test func onlyAChosenRemoteEndpointIsOnline() {
        #expect(OnlineUse.isOnline(source: .endpoint, config: remote))
        #expect(!OnlineUse.isOnline(source: .local, config: remote))
        #expect(!OnlineUse.isOnline(source: .endpoint, config: local))
        #expect(!OnlineUse.isOnline(source: .endpoint, config: nil))
    }

    @Test func writeForMeFollowsTheLanguageModelWithoutItsOwn() {
        var s = HunchSettings()
        s.engine = .endpoint
        s.endpoint = remote
        s.dictation.enabled = false
        #expect(OnlineUse.features(s) == ["suggestions", "Write for me"])
        // Dictation cleanup runs on Write for me's model (review S5).
        s.dictation.enabled = true
        s.dictation.cleanupEnabled = true
        #expect(OnlineUse.features(s) == ["suggestions", "Write for me", "dictation cleanup"])
        s.dictation.cleanupEnabled = false
        #expect(OnlineUse.features(s) == ["suggestions", "Write for me"])
        s.useWritingModel = true
        #expect(OnlineUse.features(s) == ["suggestions"])
        s.writeEngine = .endpoint
        s.writeEndpoint = remote
        s.engine = .local
        #expect(OnlineUse.features(s) == ["Write for me"])
        s.dictation.cleanupEnabled = true
        #expect(OnlineUse.features(s) == ["Write for me", "dictation cleanup"])
    }

    @Test func promptModelOnline() {
        #expect(PromptModel(name: "C", prefix: "$\\", source: .endpoint(remote)).isOnline)
        #expect(!PromptModel(name: "L", prefix: "$\\", source: .local).isOnline)
        #expect(!PromptModel(name: "O", prefix: "$\\", source: .endpoint(local)).isOnline)
    }

    /// Local-only apps get only on-Mac prompt models (the user, 2026-12-04).
    @Test func localOnlyAppsSkipOnlineModels() {
        let models = [PromptModel(name: "C", prefix: "$c", source: .endpoint(remote)),
                      PromptModel(name: "L", prefix: "$l", source: .local),
                      PromptModel(name: "O", prefix: "$o", source: .endpoint(local))]
        #expect(PromptModel.usable(models, localOnly: true).map(\.name) == ["L", "O"])
        #expect(PromptModel.usable(models, localOnly: false).map(\.name) == ["C", "L", "O"])
    }

    @Test func promptModelsRoundTrip() throws {
        var s = HunchSettings()
        s.directPrompts = [PromptModel(name: "C", prefix: "$c\\", source: .endpoint(remote)),
                           PromptModel(name: "L", prefix: "$\\", source: .local)]
        let back = try JSONDecoder().decode(HunchSettings.self, from: JSONEncoder().encode(s))
        #expect(back.directPrompts == s.directPrompts)
    }

    @Test func endpointConfigFromBeforeProvidersDecodes() throws {
        let json = #"{"baseURL":"http://127.0.0.1:1/v1","model":"m","api":"completions","allowNonLoopback":false,"timeoutSeconds":10}"#
        let config = try JSONDecoder().decode(EndpointConfig.self, from: Data(json.utf8))
        #expect(config.provider == nil)
    }
}
