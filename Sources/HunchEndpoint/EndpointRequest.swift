// Pure request building and stream-delta parsing for OpenAI-compatible servers.
import Foundation
import HunchCore
import HunchPrompt
import HunchText

public enum EndpointPrompt: Sendable, Equatable {
    case raw(String)
    case chat(user: String, assistantPrefill: String)
}

public enum EndpointRequestBuilder {
    /// Placeholder chat markers used only to let `ChatPrefillFramer` tell its turns apart; they
    /// never reach the wire (turns are rebuilt as JSON messages).
    static let userOpen = "\u{1}gt-user\u{1}"
    static let turnClose = "\u{1}gt-close\u{1}"
    static let assistantOpen = "\u{1}gt-assistant\u{1}"

    /// Profile of the remote model as seen by the framers.
    public static func profile(for api: EndpointAPI) -> ModelProfile {
        switch api {
        case .completions:
            ModelProfile(family: .unknown, isInstruct: false, markers: nil, addsBOS: false, contextLength: 4096,
                         slidingWindow: nil, architecture: "endpoint", displayName: "endpoint")
        case .chatCompletions:
            ModelProfile(family: .unknown, isInstruct: true,
                         markers: ChatMarkers(userOpen: userOpen, turnClose: turnClose, assistantOpen: assistantOpen),
                         addsBOS: false, contextLength: 4096, slidingWindow: nil, architecture: "endpoint",
                         displayName: "endpoint")
        }
    }

    public static func prompt(from framed: FramedPrompt, api: EndpointAPI) -> EndpointPrompt {
        switch api {
        case .completions:
            return .raw(framed.segments.map(\.text).joined())
        case .chatCompletions:
            enum Phase { case before, user, assistant }
            var phase = Phase.before
            var user = "", assistant = ""
            for segment in framed.segments {
                if segment.kind == .control {
                    switch segment.text {
                    case userOpen: phase = .user
                    case turnClose: phase = .before
                    case assistantOpen: phase = .assistant
                    default: break
                    }
                    continue
                }
                switch phase {
                case .user: user += segment.text
                case .assistant: assistant += segment.text
                case .before: break
                }
            }
            return .chat(user: user, assistantPrefill: assistant)
        }
    }

    /// The label `withoutPrefill` puts before the text: with a word to echo between start and end, or
    /// `continueLabel` when there is none.
    static let echoLabelStart = "\n\nMy text so far. Start your reply with its last word, \""
    static let echoLabelEnd = "\", exactly as written, and go on from there:\n"
    static let continueLabel = "\n\nMy text so far. Write only what comes right after it:\n"

    /// For providers that refuse a conversation ending with the model's own turn (Anthropic): the text
    /// before the caret moves from the start of the reply to the end of the user turn, after a label
    /// asking the model to begin its reply with the text's last word. That word becomes the required
    /// prefix, so the stream takes it off, and a reply that answers instead of continuing still ends
    /// as a mismatch. The assistant marker stays with nothing after it, so no assistant message is
    /// sent. A prompt without chat turns, or with no text, comes back unchanged.
    public static func withoutPrefill(_ framed: FramedPrompt) -> FramedPrompt {
        func isMarker(_ segment: PromptSegment, _ marker: String) -> Bool {
            segment.kind == .control && segment.text == marker
        }
        guard let open = framed.segments.lastIndex(where: { isMarker($0, assistantOpen) }),
              let close = framed.segments[..<open].lastIndex(where: { isMarker($0, turnClose) }) else { return framed }
        let reply = framed.segments[(open + 1)...]
        let text = reply.filter { $0.kind != .control }.map(\.text).joined() + framed.requiredPrefix
        guard !text.isEmpty else { return framed }
        let echo = echoWord(of: text)
        let label = echo.isEmpty ? continueLabel : echoLabelStart + echo + echoLabelEnd
        var segments = Array(framed.segments[..<close])
        segments.append(PromptSegment(text: label + text, kind: .content, stability: .perKeystroke, label: "text"))
        segments.append(contentsOf: framed.segments[close...open])
        segments.append(contentsOf: reply.filter { $0.kind == .control })
        var out = framed
        out.segments = segments
        out.requiredPrefix = echo
        return out
    }

    /// The word the model is asked to echo: the run at the end of `text` with no space or CJK
    /// character in it. Empty when the text ends with a space, a line break or a CJK character (CJK
    /// needs no space after it), or when the run is longer than `Healing.maxPartialWordLength` (a
    /// link or a pasted token).
    static func echoWord(of text: String) -> String {
        var start = text.endIndex
        var length = 0
        while start > text.startIndex {
            let previous = text.index(before: start)
            let character = text[previous]
            if character.isWhitespace || TextMeasure.isCJK(character) { break }
            length += 1
            if length > Healing.maxPartialWordLength { return "" }
            start = previous
        }
        return String(text[start...])
    }

    public static func path(for api: EndpointAPI) -> [String] {
        api == .completions ? ["completions"] : ["chat", "completions"]
    }

    public static func endpointURL(base: URL, api: EndpointAPI) -> URL {
        var url = base
        let tail = path(for: api)
        let existing = base.pathComponents.suffix(tail.count)
        if Array(existing) == tail { return base }
        for part in tail { url = url.appendingPathComponent(part) }
        return url
    }

    public static func body(config: EndpointConfig, prompt: EndpointPrompt, decode: DecodeConfig,
                            allowNewlines: Bool) throws -> Data {
        var object: [String: Any] = [
            "model": config.model,
            (config.provider ?? .custom).tokenLimitField: max(1, decode.maxTokens),
            "temperature": 0,
            "stream": true,
        ]
        if !allowNewlines { object["stop"] = ["\n"] }
        // DeepSeek's models think first by default: the reasoning eats a suggestion's few tokens and
        // the answer comes back empty, and it would be far too slow anyway. Suggestions only: drafts
        // (`writeBody`) and direct prompts (`chatBody`) keep the provider's thinking.
        if config.provider == .deepSeek { object["thinking"] = ["type": "disabled"] }
        if config.provider == .moonshot { object.merge(kimiSuggestionThinking(model: config.model)) { $1 } }
        fitSampling(&object, config: config)
        addPrompt(prompt, config: config, to: &object)
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Tokens added to the limit of a request whose model thinks before it answers (Claude 5, Kimi
    /// unless thinking is turned off): the thinking counts against the limit. A suggestion still
    /// stops at its word budget.
    static let thinkingTokens = 1024

    /// Claude 5 models think by default through the compatibility endpoint; earlier ones only when
    /// asked, which Hunch never does. An ID with no version (e.g. Mythos Preview) counts as thinking.
    static func claudeThinksByDefault(_ model: String) -> Bool {
        let parts = model.lowercased().split { !$0.isLetter && !$0.isNumber }
        guard let major = parts.lazy.compactMap({ $0.count <= 2 ? Int($0) : nil }).first else { return true }
        return major >= 5
    }

    /// Kimi K3 models (`kimi-k3`, `kimi-k3.1-pro`, …) always think.
    static func isKimiK3(_ model: String) -> Bool { model.lowercased().hasPrefix("kimi-k3") }

    /// How a Kimi suggestion keeps its few tokens from going to thinking, per Moonshot's model
    /// parameter reference: K3 models always think and take the least `reasoning_effort`; K2 models
    /// turn thinking off, except the code ones, which always think and refuse "disabled".
    static func kimiSuggestionThinking(model: String) -> [String: Any] {
        let id = model.lowercased()
        if isKimiK3(id) { return ["reasoning_effort": "low"] }
        if id.hasPrefix("kimi-k2"), !id.contains("code") { return ["thinking": ["type": "disabled"]] }
        return [:]
    }

    /// Fits a suggestion or draft body's token limit, temperature and stops to what the provider
    /// takes. Anthropic rejects stops that are only whitespace, and its newer models any temperature
    /// below 1: both go, so the provider's defaults apply, and a Claude 5 limit gets room for
    /// thinking. Each Kimi model has one fixed temperature and refuses any other, so none is sent;
    /// the limit gets room unless the body turns thinking off.
    static func fitSampling(_ object: inout [String: Any], config: EndpointConfig) {
        let field = (config.provider ?? .custom).tokenLimitField
        func addThinkingRoom() {
            if let limit = object[field] as? Int { object[field] = limit + thinkingTokens }
        }
        switch config.provider {
        case .anthropic:
            if claudeThinksByDefault(config.model) { addThinkingRoom() }
            object["temperature"] = nil
            if let stops = object["stop"] as? [String] {
                let kept = stops.filter { $0.contains { !$0.isWhitespace } }
                object["stop"] = kept.isEmpty ? nil : kept
            }
        case .moonshot:
            let thinkingOff = (object["thinking"] as? [String: String])?["type"] == "disabled"
            if !thinkingOff { addThinkingRoom() }
            object["temperature"] = nil
        default:
            return
        }
    }

    /// A write-for-me body: a long answer with newlines, a little temperature for natural prose.
    public static func writeBody(config: EndpointConfig, prompt: EndpointPrompt, decode: DecodeConfig,
                                 stops: [String], temperature: Double = 0.3) throws -> Data {
        var object: [String: Any] = [
            "model": config.model,
            (config.provider ?? .custom).tokenLimitField: max(1, decode.maxTokens),
            "temperature": temperature,
            "stream": true,
        ]
        if !stops.isEmpty { object["stop"] = Array(stops.prefix(4)) }
        fitSampling(&object, config: config)
        addPrompt(prompt, config: config, to: &object)
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Puts the prompt in the body, with what the provider needs to continue the text (not answer it).
    static func addPrompt(_ prompt: EndpointPrompt, config: EndpointConfig, to object: inout [String: Any]) {
        switch prompt {
        case .raw(let text):
            object["prompt"] = text
        case .chat(let user, let prefill):
            var messages: [[String: Any]] = [["role": "user", "content": user]]
            if !prefill.isEmpty {
                var turn: [String: Any] = ["role": "assistant", "content": prefill]
                // DeepSeek treats a last assistant turn as finished and answers anew unless it is
                // marked as a prefix (beta API, see `endpointURL(config:prompt:)`).
                if config.provider == .deepSeek { turn["prefix"] = true }
                // Kimi does the same unless the turn is marked partial (Partial Mode).
                if config.provider == .moonshot { turn["partial"] = true }
                messages.append(turn)
            }
            object["messages"] = messages
        }
    }

    /// Where a suggestion or draft request goes. DeepSeek continues an assistant prefix only on its
    /// beta address (`https://api.deepseek.com/beta`).
    public static func endpointURL(config: EndpointConfig, prompt: EndpointPrompt) -> URL {
        if config.provider == .deepSeek, case .chat(_, let prefill) = prompt, !prefill.isEmpty,
           var parts = URLComponents(url: config.baseURL, resolvingAgainstBaseURL: false) {
            parts.path = "/beta"
            if let beta = parts.url { return endpointURL(base: beta, api: config.api) }
        }
        return endpointURL(base: config.baseURL, api: config.api)
    }

    /// A direct-prompt body: the turns as they are, nothing added (no system prompt, no sampling
    /// settings, so the provider's defaults apply).
    public static func chatBody(config: EndpointConfig, turns: [ChatTurn], maxTokens: Int) throws -> Data {
        let object: [String: Any] = [
            "model": config.model,
            (config.provider ?? .custom).tokenLimitField: max(1, maxTokens),
            "stream": true,
            "messages": turns.map { ["role": $0.role.rawValue, "content": $0.text] },
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// The error a streamed event (or a plain JSON body) reports instead of text: some services
    /// answer 200 and send `{"error": …}`. Its HTTP-like code when it has one; the message itself is
    /// never shown or logged.
    public static func streamError(fromEventData data: String) -> EndpointError? {
        guard let raw = data.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let error = root["error"], !(error is NSNull) else { return nil }
        let object = error as? [String: Any]
        let code = (object?["code"] as? Int) ?? (object?["status"] as? Int) ?? (root["status"] as? Int)
        if let code, (400..<600).contains(code) { return .http(status: code) }
        return .badResponse
    }

    /// Text carried by one streamed JSON event, or nil if it has none.
    public static func delta(fromEventData data: String) -> String? {
        guard let raw = data.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let choice = (root["choices"] as? [[String: Any]])?.first else { return nil }
        if let text = choice["text"] as? String { return text }
        if let delta = choice["delta"] as? [String: Any], let content = delta["content"] as? String { return content }
        if let message = choice["message"] as? [String: Any], let content = message["content"] as? String { return content }
        return nil
    }

    /// Removes the healed required prefix from accumulated output. `text` is nil while the output
    /// is still a proper prefix of it; `mismatch` means the output cannot start with it.
    public static func stripRequiredPrefix(_ accumulated: String, required: String)
        -> (text: String?, mismatch: Bool) {
        if required.isEmpty { return (accumulated, false) }
        if accumulated.hasPrefix(required) { return (String(accumulated.dropFirst(required.count)), false) }
        if required.hasPrefix(accumulated) { return (nil, false) }
        return (nil, true)
    }
}
