import HunchCore
import Testing
@testable import HunchPrompt

/// Gemma 4 12B's own prompt: the detailed wording and more screen text (`LargeModelPrompt`).
@Suite struct LargeModelPromptTests {
    private func profile(_ billions: Double?, family: ModelFamily = .gemma, instruct: Bool = true,
                         markers: ChatMarkers? = KnownChatMarkers.gemma4EmptyThought) -> ModelProfile {
        ModelProfile(family: family, isInstruct: instruct, markers: markers, addsBOS: true, contextLength: 262_144,
                     slidingWindow: 1024, architecture: "gemma4", displayName: "x", parameterBillions: billions)
    }

    @Test func onlyGemma4TwelveB() {
        #expect(LargeModelPrompt.applies(to: profile(12), switchOn: true))
        #expect(!LargeModelPrompt.applies(to: profile(12), switchOn: false))
        #expect(!LargeModelPrompt.applies(to: profile(26), switchOn: true))
        #expect(!LargeModelPrompt.applies(to: profile(7.5, markers: KnownChatMarkers.gemma4), switchOn: true))   // E4B
        #expect(!LargeModelPrompt.applies(to: profile(nil), switchOn: true))
        #expect(!LargeModelPrompt.applies(to: profile(12, markers: KnownChatMarkers.gemma3), switchOn: true))    // Gemma 3 12B
        #expect(!LargeModelPrompt.applies(to: profile(12, instruct: false), switchOn: true))
        #expect(!LargeModelPrompt.applies(to: profile(14, family: .qwen), switchOn: true))
    }

    @Test func picksTheDetailedWordingUnlessOneIsAskedFor() {
        let registry = DefaultFramerRegistry()
        #expect(registry.framer(for: profile(12), override: nil).id == "chat-prefill-d1")
        #expect(registry.framer(for: profile(12), override: "chat-prefill-i1g1").id == "chat-prefill-i1g1")
        #expect(registry.framer(for: profile(7.5, markers: KnownChatMarkers.gemma4), override: nil).id == "chat-prefill-i1g1")
        #expect(registry.framer(for: profile(26), override: nil).id == "chat-prefill-i1g1")
    }

    @Test func raisesTheScreenLimitOnlyFromTheDefault() {
        var input = PromptInput(before: "Sounds", after: "", surface: .chat)
        input.screenTokenLimit = HunchSettings.defaultScreenContextTokenLimit
        LargeModelPrompt.apply(&input)
        #expect(input.screenTokenLimit == 3500)
        input.screenTokenLimit = 800
        LargeModelPrompt.apply(&input)
        #expect(input.screenTokenLimit == 800)
    }
}
