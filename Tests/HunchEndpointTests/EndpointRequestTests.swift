import Foundation
import Testing
@testable import HunchEndpoint
import HunchCore
import HunchPrompt

@Suite struct EndpointRequestTests {
    let config = EndpointConfig(baseURL: URL(string: "http://127.0.0.1:11434/v1")!, model: "m")

    private func json(_ data: Data) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    @Test func completionsBody() throws {
        let body = try EndpointRequestBuilder.body(config: config, prompt: .raw("Hi"),
                                                   decode: DecodeConfig(maxTokens: 12), allowNewlines: false)
        let o = json(body)
        #expect(o["prompt"] as? String == "Hi")
        #expect(o["max_tokens"] as? Int == 12)
        #expect(o["temperature"] as? Int == 0)
        #expect(o["stream"] as? Bool == true)
        #expect(o["stop"] as? [String] == ["\n"])
        #expect(o["model"] as? String == "m")
    }

    @Test func noStopWhenNewlinesAllowed() throws {
        let body = try EndpointRequestBuilder.body(config: config, prompt: .raw("Hi"), decode: DecodeConfig(),
                                                   allowNewlines: true)
        #expect(json(body)["stop"] == nil)
    }

    @Test func chatBodyHasAssistantPrefill() throws {
        let body = try EndpointRequestBuilder.body(config: config, prompt: .chat(user: "U", assistantPrefill: "Dear"),
                                                   decode: DecodeConfig(), allowNewlines: false)
        let messages = json(body)["messages"] as! [[String: String]]
        #expect(messages == [["role": "user", "content": "U"], ["role": "assistant", "content": "Dear"]])
    }

    @Test func deepSeekSuggestionContinuesPrefixWithoutThinking() throws {
        let deepSeek = EndpointConfig(baseURL: URL(string: "https://api.deepseek.com/v1")!, model: "deepseek-flash",
                                      api: .chatCompletions, allowNonLoopback: true, provider: .deepSeek)
        let prompt = EndpointPrompt.chat(user: "U", assistantPrefill: "Dear")
        let o = json(try EndpointRequestBuilder.body(config: deepSeek, prompt: prompt, decode: DecodeConfig(),
                                                     allowNewlines: false))
        let messages = o["messages"] as! [[String: Any]]
        #expect(messages.last?["prefix"] as? Bool == true)
        #expect((o["thinking"] as? [String: String]) == ["type": "disabled"])
        #expect(EndpointRequestBuilder.endpointURL(config: deepSeek, prompt: prompt).absoluteString
            == "https://api.deepseek.com/beta/chat/completions")
        // No prefill: the normal address.
        #expect(EndpointRequestBuilder.endpointURL(config: deepSeek, prompt: .chat(user: "U", assistantPrefill: ""))
            .absoluteString == "https://api.deepseek.com/v1/chat/completions")
    }

    @Test func deepSeekDraftsKeepThinking() throws {
        let deepSeek = EndpointConfig(baseURL: URL(string: "https://api.deepseek.com/v1")!, model: "deepseek-flash",
                                      api: .chatCompletions, allowNonLoopback: true, provider: .deepSeek)
        let write = json(try EndpointRequestBuilder.writeBody(config: deepSeek,
                                                              prompt: .chat(user: "U", assistantPrefill: "Hi"),
                                                              decode: DecodeConfig(), stops: []))
        #expect(write["thinking"] == nil)
        #expect((write["messages"] as! [[String: Any]]).last?["prefix"] as? Bool == true)
        let chat = json(try EndpointRequestBuilder.chatBody(config: deepSeek, turns: [ChatTurn(.user, "Q")],
                                                            maxTokens: 100))
        #expect(chat["thinking"] == nil)
    }

    private func claude(_ model: String) -> EndpointConfig {
        EndpointConfig(baseURL: URL(string: "https://api.anthropic.com/v1")!, model: model, api: .chatCompletions,
                       allowNonLoopback: true, provider: .anthropic)
    }

    private var anthropic: EndpointConfig { claude("claude-opus-5-5") }

    @Test func anthropicSuggestionBodyHasNoTemperatureOrStopAndRoomToThink() throws {
        let o = json(try EndpointRequestBuilder.body(config: anthropic, prompt: .chat(user: "U", assistantPrefill: ""),
                                                     decode: DecodeConfig(maxTokens: 24), allowNewlines: false))
        #expect(o["temperature"] == nil)
        #expect(o["stop"] == nil)
        #expect(o["max_tokens"] as? Int == 24 + 1024)
        #expect(o["thinking"] == nil)
        let messages = o["messages"] as! [[String: Any]]
        #expect(messages.count == 1)
        #expect(messages.last?["role"] as? String == "user")
    }

    @Test func anthropicWriteBodyDropsTemperatureAndWhitespaceStops() throws {
        let o = json(try EndpointRequestBuilder.writeBody(config: anthropic, prompt: .chat(user: "U", assistantPrefill: ""),
                                                          decode: DecodeConfig(maxTokens: 1200),
                                                          stops: LocalWriterStops.document))
        #expect(o["temperature"] == nil)
        #expect(o["max_tokens"] as? Int == 1200 + 1024)
        let stops = o["stop"] as? [String] ?? []
        #expect(!stops.contains("\n\n\n"))
        #expect(stops.contains("\nThe finished"))
        let cleanup = json(try EndpointRequestBuilder.writeBody(config: anthropic,
                                                                prompt: .chat(user: "U", assistantPrefill: ""),
                                                                decode: DecodeConfig(), stops: ["\n"], temperature: 0))
        #expect(cleanup["stop"] == nil)
        #expect(cleanup["temperature"] == nil)
    }

    @Test func claudeThinkingRoomFollowsModelVersion() {
        for id in ["claude-opus-5-5", "claude-haiku-5-5", "claude-sonnet-5", "claude-mythos-preview", "claude-test"] {
            #expect(EndpointRequestBuilder.claudeThinksByDefault(id), "\(id)")
        }
        for id in ["claude-opus-4-6", "claude-sonnet-4-5-20250929", "claude-haiku-4-5", "claude-3-7-sonnet-20250219"] {
            #expect(!EndpointRequestBuilder.claudeThinksByDefault(id), "\(id)")
        }
    }

    @Test func olderClaudeGetsNoThinkingRoom() throws {
        let older = claude("claude-sonnet-4-5-20250929")
        let o = json(try EndpointRequestBuilder.body(config: older, prompt: .chat(user: "U", assistantPrefill: ""),
                                                     decode: DecodeConfig(maxTokens: 24), allowNewlines: false))
        #expect(o["max_tokens"] as? Int == 24)
        #expect(o["temperature"] == nil)
        #expect(o["stop"] == nil)
        let write = json(try EndpointRequestBuilder.writeBody(config: older, prompt: .chat(user: "U", assistantPrefill: ""),
                                                              decode: DecodeConfig(maxTokens: 1200), stops: []))
        #expect(write["max_tokens"] as? Int == 1200)
    }

    private func kimi(_ model: String) -> EndpointConfig {
        EndpointConfig(baseURL: URL(string: "https://api.moonshot.ai/v1")!, model: model, api: .chatCompletions,
                       allowNonLoopback: true, provider: .moonshot)
    }

    @Test func kimiK3SuggestionContinuesWithLeastThinkingAndNoTemperature() throws {
        let o = json(try EndpointRequestBuilder.body(config: kimi("kimi-k3.1-pro"),
                                                     prompt: .chat(user: "U", assistantPrefill: "Dear"),
                                                     decode: DecodeConfig(maxTokens: 24), allowNewlines: false))
        #expect(o["temperature"] == nil)
        #expect(o["reasoning_effort"] as? String == "low")
        #expect(o["thinking"] == nil)
        #expect(o["max_tokens"] as? Int == 24 + 1024)
        #expect(o["stop"] as? [String] == ["\n"])
        let last = (o["messages"] as! [[String: Any]]).last
        #expect(last?["role"] as? String == "assistant")
        #expect(last?["partial"] as? Bool == true)
        #expect(last?["prefix"] == nil)
    }

    @Test func kimiK2SuggestionTurnsThinkingOff() throws {
        let o = json(try EndpointRequestBuilder.body(config: kimi("kimi-k2.6"),
                                                     prompt: .chat(user: "U", assistantPrefill: "Dear"),
                                                     decode: DecodeConfig(maxTokens: 24), allowNewlines: false))
        #expect(o["temperature"] == nil)
        #expect((o["thinking"] as? [String: String]) == ["type": "disabled"])
        #expect(o["reasoning_effort"] == nil)
        #expect(o["max_tokens"] as? Int == 24)
        #expect((o["messages"] as! [[String: Any]]).last?["partial"] as? Bool == true)
        // The code models always think and refuse "disabled": they get room to think instead.
        for model in ["kimi-k2.7-code", "kimi-k2.7-code-highspeed"] {
            let code = json(try EndpointRequestBuilder.body(config: kimi(model),
                                                            prompt: .chat(user: "U", assistantPrefill: "Dear"),
                                                            decode: DecodeConfig(maxTokens: 24), allowNewlines: false))
            #expect(code["thinking"] == nil)
            #expect(code["reasoning_effort"] == nil)
            #expect(code["temperature"] == nil)
            #expect(code["max_tokens"] as? Int == 24 + 1024)
        }
    }

    @Test func kimiDraftKeepsThinkingWithoutTemperature() throws {
        let o = json(try EndpointRequestBuilder.writeBody(config: kimi("kimi-k3.1-pro"),
                                                          prompt: .chat(user: "U", assistantPrefill: "Hi"),
                                                          decode: DecodeConfig(maxTokens: 1200), stops: []))
        #expect(o["temperature"] == nil)
        #expect(o["reasoning_effort"] == nil)
        #expect(o["thinking"] == nil)
        #expect(o["max_tokens"] as? Int == 1200 + 1024)
        #expect((o["messages"] as! [[String: Any]]).last?["partial"] as? Bool == true)
        // K2.6 thinks by default and a draft leaves it on, so it gets the same room.
        let k2 = json(try EndpointRequestBuilder.writeBody(config: kimi("kimi-k2.6"),
                                                           prompt: .chat(user: "U", assistantPrefill: "Hi"),
                                                           decode: DecodeConfig(maxTokens: 1200), stops: []))
        #expect(k2["thinking"] == nil)
        #expect(k2["max_tokens"] as? Int == 1200 + 1024)
        // A direct prompt is the user's own conversation: nothing is added.
        let chat = json(try EndpointRequestBuilder.chatBody(config: kimi("kimi-k3.1-pro"), turns: [ChatTurn(.user, "Q")],
                                                            maxTokens: 100))
        #expect(chat["reasoning_effort"] == nil)
        #expect(chat["temperature"] == nil)
    }

    @Test func otherProvidersUnchanged() throws {
        let o = json(try EndpointRequestBuilder.body(config: config, prompt: .chat(user: "U", assistantPrefill: "Dear"),
                                                     decode: DecodeConfig(), allowNewlines: false))
        #expect(o["thinking"] == nil)
        #expect(o["temperature"] as? Int == 0)
        #expect((o["messages"] as! [[String: Any]]).last?["prefix"] == nil)
    }

    @Test func urlJoining() {
        let base = URL(string: "http://127.0.0.1:11434/v1")!
        #expect(EndpointRequestBuilder.endpointURL(base: base, api: .completions).path == "/v1/completions")
        #expect(EndpointRequestBuilder.endpointURL(base: base, api: .chatCompletions).path == "/v1/chat/completions")
        let full = URL(string: "http://127.0.0.1:1/v1/completions")!
        #expect(EndpointRequestBuilder.endpointURL(base: full, api: .completions) == full)
    }

    @Test func deltas() {
        #expect(EndpointRequestBuilder.delta(fromEventData: #"{"choices":[{"text":" there"}]}"#) == " there")
        #expect(EndpointRequestBuilder.delta(fromEventData: #"{"choices":[{"delta":{"content":"yo"}}]}"#) == "yo")
        #expect(EndpointRequestBuilder.delta(fromEventData: #"{"choices":[{"delta":{"role":"assistant"}}]}"#) == nil)
        #expect(EndpointRequestBuilder.delta(fromEventData: "not json") == nil)
    }

    @Test func requiredPrefixStripping() {
        typealias B = EndpointRequestBuilder
        #expect(B.stripRequiredPrefix("hello", required: "").text == "hello")
        #expect(B.stripRequiredPrefix("wor", required: "world").text == nil)
        #expect(B.stripRequiredPrefix("wor", required: "world").mismatch == false)
        #expect(B.stripRequiredPrefix("world and", required: "world").text == " and")
        #expect(B.stripRequiredPrefix("xyz", required: "world").mismatch)
    }

    @Test func documentFramerYieldsRawPrompt() {
        let input = PromptInput(before: "Dear Sam, thanks for the", after: "")
        let profile = EndpointRequestBuilder.profile(for: .completions)
        let framed = DefaultFramerRegistry().framer(for: profile, override: nil)
            .frame(input, profile: profile, budget: 500, counter: CharacterTokenCounter())
        guard case .raw(let text) = EndpointRequestBuilder.prompt(from: framed, api: .completions) else {
            Issue.record("expected raw"); return
        }
        #expect(text.hasSuffix("Dear Sam, thanks for the") || text.hasSuffix("Dear Sam, thanks for"))
    }

    @Test func chatFramerSplitsTurns() {
        let input = PromptInput(before: "Dear Sam, thanks for the", after: "")
        let profile = EndpointRequestBuilder.profile(for: .chatCompletions)
        let framed = DefaultFramerRegistry().framer(for: profile, override: nil)
            .frame(input, profile: profile, budget: 500, counter: CharacterTokenCounter())
        guard case .chat(let user, let prefill) = EndpointRequestBuilder.prompt(from: framed, api: .chatCompletions) else {
            Issue.record("expected chat"); return
        }
        #expect(!user.isEmpty)
        #expect(!user.contains("\u{1}"))
        #expect(prefill.hasPrefix("Dear Sam"))
    }
}

@Suite struct EndpointPrefillFoldTests {
    typealias B = EndpointRequestBuilder

    /// A chat prompt for `before`, healed as the chat framer heals it.
    private func framed(_ before: String) -> FramedPrompt {
        let healed = Healing.split(before: before)
        return FramedPrompt(segments: [
            PromptSegment(text: B.userOpen, kind: .control, stability: .stable),
            PromptSegment(text: "Continue my text.", kind: .content, stability: .stable),
            PromptSegment(text: B.turnClose, kind: .control, stability: .perField),
            PromptSegment(text: B.assistantOpen, kind: .control, stability: .perField),
            PromptSegment(text: healed.promptText, kind: .content, stability: .perKeystroke, label: "text"),
        ], requiredPrefix: healed.requiredPrefix, framerID: "test", style: .chatPrefill)
    }

    /// The folded prompt's user turn, assistant prefill and required prefix.
    private func fold(_ before: String) -> (user: String, prefill: String, required: String) {
        let out = B.withoutPrefill(framed(before))
        guard case .chat(let user, let prefill) = B.prompt(from: out, api: .chatCompletions) else {
            Issue.record("expected chat")
            return ("", "", "")
        }
        return (user, prefill, out.requiredPrefix)
    }

    private func echoLabel(_ word: String) -> String { B.echoLabelStart + word + B.echoLabelEnd }

    @Test func finishedWordIsEchoed() {
        let f = fold("The quick brown fox jumps over the")
        #expect(f.user == "Continue my text." + echoLabel("the") + "The quick brown fox jumps over the")
        #expect(f.prefill.isEmpty)
        #expect(f.required == "the")
    }

    @Test func partialWordIsEchoed() {
        let f = fold("The quick brown fox jumps ov")
        #expect(f.user == "Continue my text." + echoLabel("ov") + "The quick brown fox jumps ov")
        #expect(f.prefill.isEmpty)
        #expect(f.required == "ov")
    }

    @Test func trailingSpaceOrLineBreakHasNoEcho() {
        let f = fold("Thanks so much for the ")
        #expect(f.user == "Continue my text." + B.continueLabel + "Thanks so much for the ")
        #expect(f.prefill.isEmpty)
        #expect(f.required.isEmpty)
        let line = fold("Dear Alex,\n")
        #expect(line.user == "Continue my text." + B.continueLabel + "Dear Alex,\n")
        #expect(line.prefill.isEmpty)
        #expect(line.required.isEmpty)
    }

    @Test func punctuationStaysWithTheWord() {
        let f = fold("Hello,")
        #expect(f.user == "Continue my text." + echoLabel("Hello,") + "Hello,")
        #expect(f.prefill.isEmpty)
        #expect(f.required == "Hello,")
    }

    @Test func cjkHasNoEcho() {
        let f = fold("我今天很")
        #expect(f.user == "Continue my text." + B.continueLabel + "我今天很")
        #expect(f.prefill.isEmpty)
        #expect(f.required.isEmpty)
        #expect(B.echoWord(of: "see 東京abc") == "abc")
    }

    @Test func longRunHasNoEcho() {
        let link = "https://example.com/a/very/long/path/to/some/page"
        let f = fold("See " + link)
        #expect(f.user == "Continue my text." + B.continueLabel + "See " + link)
        #expect(f.prefill.isEmpty)
        #expect(f.required.isEmpty)
        #expect(B.echoWord(of: "x " + String(repeating: "a", count: 40)) == String(repeating: "a", count: 40))
        #expect(B.echoWord(of: "x " + String(repeating: "a", count: 41)) == "")
    }

    @Test func emptyTextOrNoTurnsUnchanged() {
        let empty = framed("")
        #expect(B.withoutPrefill(empty) == empty)
        let document = FramedPrompt(segments: [PromptSegment(text: "Dear Sam, thanks for", kind: .content,
                                                             stability: .perKeystroke)],
                                    requiredPrefix: " the", framerID: "document-test", style: .document)
        #expect(B.withoutPrefill(document) == document)
    }

    @Test func chatFramerOutputFolds() {
        let input = PromptInput(before: "Dear Sam, thanks for the", after: "")
        let profile = B.profile(for: .chatCompletions)
        let framed = DefaultFramerRegistry().framer(for: profile, override: nil)
            .frame(input, profile: profile, budget: 500, counter: CharacterTokenCounter())
        let out = B.withoutPrefill(framed)
        guard case .chat(let user, let prefill) = B.prompt(from: out, api: .chatCompletions) else {
            Issue.record("expected chat"); return
        }
        #expect(prefill.isEmpty)
        #expect(user.hasSuffix(echoLabel("the") + "Dear Sam, thanks for the"))
        #expect(!user.contains("\u{1}"))
        #expect(out.requiredPrefix == "the")
    }
}
