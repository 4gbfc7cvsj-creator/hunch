// Direct prompts: a user-set prefix typed in any text box, then a prompt, then Tab sends the prompt
// as it is (no framing, no field or screen text) to the model the prefix belongs to. Pure.
import Foundation

/// A hosted model service with a known OpenAI-compatible chat API. `custom` is any other server.
public enum EndpointProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case custom, openAI, anthropic, openRouter, gemini, deepSeek
    case xAI, mistral, groq, together, fireworks, perplexity, cerebras, cohere, moonshot, qwen, zai, miniMax, huggingFace, nvidia

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .custom: "Custom server"
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .openRouter: "OpenRouter"
        case .gemini: "Google Gemini"
        case .deepSeek: "DeepSeek"
        case .xAI: "xAI (Grok)"
        case .mistral: "Mistral"
        case .groq: "Groq"
        case .together: "Together AI"
        case .fireworks: "Fireworks AI"
        case .perplexity: "Perplexity"
        case .cerebras: "Cerebras"
        case .cohere: "Cohere"
        case .moonshot: "Moonshot (Kimi)"
        case .qwen: "Alibaba Qwen"
        case .zai: "Z.ai (GLM)"
        case .miniMax: "MiniMax"
        case .huggingFace: "Hugging Face"
        case .nvidia: "NVIDIA NIM"
        }
    }

    /// The provider's OpenAI-compatible base URL (nil for a custom server).
    public var baseURL: URL? {
        switch self {
        case .custom: nil
        case .openAI: URL(string: "https://api.openai.com/v1")
        case .anthropic: URL(string: "https://api.anthropic.com/v1")
        case .openRouter: URL(string: "https://openrouter.ai/api/v1")
        case .gemini: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")
        case .deepSeek: URL(string: "https://api.deepseek.com/v1")
        case .xAI: URL(string: "https://api.x.ai/v1")
        case .mistral: URL(string: "https://api.mistral.ai/v1")
        case .groq: URL(string: "https://api.groq.com/openai/v1")
        case .together: URL(string: "https://api.together.xyz/v1")
        case .fireworks: URL(string: "https://api.fireworks.ai/inference/v1")
        case .perplexity: URL(string: "https://api.perplexity.ai")
        case .cerebras: URL(string: "https://api.cerebras.ai/v1")
        case .cohere: URL(string: "https://api.cohere.ai/compatibility/v1")
        case .moonshot: URL(string: "https://api.moonshot.ai/v1")
        case .qwen: URL(string: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1")
        case .zai: URL(string: "https://api.z.ai/api/paas/v4")
        case .miniMax: URL(string: "https://api.minimax.io/v1")
        case .huggingFace: URL(string: "https://router.huggingface.co/v1")
        case .nvidia: URL(string: "https://integrate.api.nvidia.com/v1")
        }
    }

    /// Hint for the model name field.
    public var modelHint: String {
        switch self {
        case .custom: "as the server lists it"
        case .openAI: "e.g. gpt-4.1-mini"
        case .anthropic: "e.g. claude-sonnet-4-5"
        case .openRouter: "e.g. anthropic/claude-sonnet-4.5"
        case .gemini: "e.g. gemini-2.5-flash"
        case .deepSeek: "e.g. deepseek-chat"
        case .xAI: "e.g. grok-4"
        case .mistral: "e.g. mistral-small-latest"
        case .groq: "e.g. llama-3.3-70b-versatile"
        case .together: "e.g. meta-llama/Llama-3.3-70B-Instruct-Turbo"
        case .fireworks: "e.g. accounts/fireworks/models/llama-v3p3-70b-instruct"
        case .perplexity: "e.g. sonar"
        case .cerebras: "e.g. llama-3.3-70b"
        case .cohere: "e.g. command-a-03-2025"
        case .moonshot: "e.g. kimi-k2-0905-preview"
        case .qwen: "e.g. qwen-plus"
        case .zai: "e.g. glm-4.6"
        case .miniMax: "e.g. MiniMax-M2"
        case .huggingFace: "e.g. openai/gpt-oss-120b"
        case .nvidia: "e.g. meta/llama-3.3-70b-instruct"
        }
    }

    /// OpenAI's newer models refuse `max_tokens` and want `max_completion_tokens`.
    public var tokenLimitField: String { self == .openAI ? "max_completion_tokens" : "max_tokens" }

    /// The Keychain account a preset's key lives under: one key per provider, shared by every model
    /// and feature that uses it.
    public var keychainAccount: String? { self == .custom ? nil : "provider.\(rawValue)" }

    /// Where to get a key.
    public var keyPage: URL? {
        switch self {
        case .custom: nil
        case .openAI: URL(string: "https://platform.openai.com/api-keys")
        case .anthropic: URL(string: "https://console.anthropic.com/settings/keys")
        case .openRouter: URL(string: "https://openrouter.ai/keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .deepSeek: URL(string: "https://platform.deepseek.com/api_keys")
        case .xAI: URL(string: "https://console.x.ai")
        case .mistral: URL(string: "https://console.mistral.ai/api-keys")
        case .groq: URL(string: "https://console.groq.com/keys")
        case .together: URL(string: "https://api.together.ai/settings/api-keys")
        case .fireworks: URL(string: "https://fireworks.ai/account/api-keys")
        case .perplexity: URL(string: "https://www.perplexity.ai/account/api/keys")
        case .cerebras: URL(string: "https://cloud.cerebras.ai")
        case .cohere: URL(string: "https://dashboard.cohere.com/api-keys")
        case .moonshot: URL(string: "https://platform.moonshot.ai/console/api-keys")
        case .qwen: URL(string: "https://modelstudio.console.alibabacloud.com")
        case .zai: URL(string: "https://z.ai/manage-apikey/apikey-list")
        case .miniMax: URL(string: "https://platform.minimax.io/user-center/basic-information/interface-key")
        case .huggingFace: URL(string: "https://huggingface.co/settings/tokens")
        case .nvidia: URL(string: "https://build.nvidia.com")
        }
    }
}

/// One turn of a direct-prompt conversation.
public struct ChatTurn: Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public var role: Role
    public var text: String
    public init(_ role: Role, _ text: String) {
        self.role = role
        self.text = text
    }
}

/// Answers a direct-prompt conversation as it stands (the last turn is the user's), streaming the
/// answer so far to `partial`. Nothing is added to the turns: no system prompt, no context.
public protocol DirectPromptGenerating: Sendable {
    func chat(_ turns: [ChatTurn], partial: @escaping @Sendable (String) -> Void) async throws -> String
    func cancelChats()
}

/// A model a prefix sends prompts to.
public struct PromptModel: Codable, Sendable, Equatable, Identifiable {
    public enum Source: Codable, Sendable, Equatable {
        /// The local instruct model (Write for me's writing model, else the Language Model).
        case local
        case endpoint(EndpointConfig)
    }

    public var id: UUID
    /// Shown in the hint and the panel ("Ask Claude").
    public var name: String
    /// The old typed prefix (e.g. `$\`). Kept for files written before macros; no longer triggers.
    public var prefix: String
    public var source: Source
    /// The macro name typed after the Ask trigger (`/claude what's…`). Empty: never triggers.
    public var command: String

    public init(id: UUID = UUID(), name: String, prefix: String = "", source: Source, command: String? = nil) {
        self.id = id
        self.name = name
        self.prefix = prefix
        self.source = source
        self.command = command ?? Self.commandName(from: name)
    }

    private enum CodingKeys: String, CodingKey { case id, name, prefix, source, command }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? ""
        source = try c.decode(Source.self, forKey: .source)
        // Files from before macros: the model's name becomes its macro name ("Claude" → "claude"),
        // except for a model saved with no prefix, which the old UI said never triggers: it stays off.
        command = try c.decodeIfPresent(String.self, forKey: .command)
            ?? (prefix.isEmpty ? "" : Self.commandName(from: name))
    }

    /// Makes macro names unique, case-insensitively: a later model with a name an earlier one has gets a
    /// number ("claude2", "claude3"), or none at all when that would be over the length limit.
    public static func uniquingCommands(_ models: [PromptModel]) -> [PromptModel] {
        var seen = Set<String>()
        return models.map { model in
            var out = model
            guard !out.command.isEmpty else { return out }
            if seen.contains(out.command.lowercased()) {
                let base = out.command
                var n = 2
                while true {
                    let candidate = "\(base)\(n)"
                    if candidate.count <= 24, !seen.contains(candidate.lowercased()) { out.command = candidate; break }
                    if candidate.count > 24 { out.command = ""; break }
                    n += 1
                }
            }
            if !out.command.isEmpty { seen.insert(out.command.lowercased()) }
            return out
        }
    }

    /// A macro name from a display name: lowercase letters, digits, "-" and "_" only.
    public static func commandName(from name: String) -> String {
        String(name.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.prefix(24))
    }

    /// The text leaves this Mac.
    public var isOnline: Bool {
        guard case .endpoint(let config) = source else { return false }
        return !EndpointHost.isLoopback(config.baseURL)
    }

    /// The prompt models usable in an app: in an app set to local only (`engineOverride == .local`), none that
    /// sends text off this Mac (the user, 2026-12-04; job 61 S2).
    public static func usable(_ models: [PromptModel], localOnly: Bool) -> [PromptModel] {
        localOnly ? models.filter { !$0.isOnline } : models
    }
}

/// The one loopback rule: the Settings UI, the core and `EndpointURLPolicy` all use it.
public enum EndpointHost {
    public static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host(percentEncoded: false) else { return false }
        return isLoopbackHost(host)
    }

    /// Loopback is exactly: `localhost`, a canonical dotted-quad in 127.0.0.0/8, or `::1`
    /// (also `0:0:0:0:0:0:0:1`, bracketed or not). Everything else is rejected: `*.localhost`,
    /// a trailing dot, short forms such as `127.1`, IPv4-mapped IPv6 (`::ffff:127.0.0.1`), and
    /// any hostname that merely resolves to loopback.
    public static func isLoopbackHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host == "localhost" || host == "::1" || host == "0:0:0:0:0:0:0:1" { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              parts.allSatisfy({ !$0.isEmpty && $0.count <= 3 && $0.allSatisfy { $0.isASCII && $0.isNumber } })
        else { return false }
        let numbers = parts.compactMap { Int($0) }
        return numbers.count == 4 && numbers.allSatisfy { (0...255).contains($0) } && numbers[0] == 127
    }
}

/// A prefix followed by a prompt right before the caret.
public struct DirectPromptMatch: Sendable, Equatable {
    /// Which model (index into the list given to `detect`).
    public var modelIndex: Int
    /// The prompt as typed after the prefix, trimmed. Empty: the prefix alone (Tab opens an empty panel).
    public var prompt: String
    /// Characters from the start of the prefix to the caret: what an answer replaces.
    public var span: String
}

public enum DirectPromptTrigger {
    /// Longest prompt looked at; a prefix further back than this from the caret doesn't count.
    public static let maxPromptCharacters = 2000

    /// The prefix nearest the caret on the caret's line, and the prompt after it (maybe none). Of two
    /// prefixes ending in the same place, the longer one wins (`$c\` over `c\`).
    public static func detect(before: String, prefixes: [String]) -> DirectPromptMatch? {
        // Any line break ends a line, "\r\n" (one Character) included.
        let line = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last.map(String.init)
            ?? before
        let window = String(line.suffix(maxPromptCharacters + 64))
        var best: (range: Range<String.Index>, index: Int)?
        for (index, prefix) in prefixes.enumerated() where isUsable(prefix) {
            guard let range = window.range(of: prefix, options: .backwards) else { continue }
            if let current = best {
                if range.upperBound < current.range.upperBound { continue }
                if range.upperBound == current.range.upperBound,
                   prefix.count <= prefixes[current.index].count { continue }
            }
            best = (range, index)
        }
        guard let best else { return nil }
        let prompt = String(window[best.range.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard prompt.count <= maxPromptCharacters else { return nil }
        return DirectPromptMatch(modelIndex: best.index, prompt: prompt,
                                 span: String(window[best.range.lowerBound...]))
    }

    /// A prefix can be used: not empty, no whitespace.
    public static func isUsable(_ prefix: String) -> Bool {
        !prefix.isEmpty && !prefix.contains(where: \.isWhitespace)
    }

    /// Why a prefix can't be saved, or nil. `others`: the other models' prefixes.
    public static func problem(with prefix: String, others: [String]) -> String? {
        if prefix.isEmpty { return nil }  // no prefix: the model is kept but never triggered
        if prefix.contains(where: \.isWhitespace) { return "A prefix can't contain spaces." }
        if prefix.allSatisfy({ $0.isLetter || $0.isNumber }) {
            return "Use at least one symbol (like $ or \\), or ordinary words would trigger it."
        }
        if others.contains(prefix) { return "Another model already uses this prefix." }
        return nil
    }
}
