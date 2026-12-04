// Pure request building and stream-delta parsing for OpenAI-compatible servers.
import Foundation
import HunchCore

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
        addPrompt(prompt, config: config, to: &object)
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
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
