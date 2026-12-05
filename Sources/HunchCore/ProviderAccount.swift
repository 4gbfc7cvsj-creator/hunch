// Model providers set up once in Settings (a hosted service with its key, or a custom server) and
// picked by name wherever a model is chosen. Pure.
import Foundation

public struct ProviderAccount: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: EndpointProvider
    /// For a custom server, the user's name for it ("Ollama"); a preset shows its own name.
    public var customName: String
    public var baseURL: URL
    /// Where its key lives in the Keychain (it may hold none: a server without keys).
    public var keychainAccount: String

    public init(id: UUID = UUID(), kind: EndpointProvider, customName: String = "", baseURL: URL,
                keychainAccount: String? = nil) {
        self.id = id
        self.kind = kind
        self.customName = customName
        self.baseURL = baseURL
        self.keychainAccount = keychainAccount ?? kind.keychainAccount ?? "provider.custom.\(id.uuidString)"
    }

    /// A preset with its own address.
    public static func preset(_ kind: EndpointProvider) -> ProviderAccount? {
        guard let url = kind.baseURL else { return nil }
        return ProviderAccount(kind: kind, baseURL: url)
    }

    public var name: String {
        if kind != .custom { return kind.displayName }
        let trimmed = customName.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? (baseURL.host ?? "Custom server") : trimmed
    }

    /// The server isn't on this Mac.
    public var isOnline: Bool { !EndpointHost.isLoopback(baseURL) }

    /// A model on this provider, ready to send requests to.
    public func config(model: String, api: EndpointAPI = .chatCompletions, timeoutSeconds: Double? = nil) -> EndpointConfig {
        EndpointConfig(baseURL: baseURL, model: model, api: kind == .custom ? api : .chatCompletions,
                       allowNonLoopback: isOnline, keychainAccount: keychainAccount,
                       timeoutSeconds: timeoutSeconds ?? (isOnline ? 20 : 10),
                       provider: kind == .custom ? nil : kind, providerID: id)
    }

    /// The provider a config was made from: by id when it has one (nil if that provider is gone),
    /// else by address (configs from before providers).
    public static func owning(_ config: EndpointConfig, in providers: [ProviderAccount]) -> ProviderAccount? {
        if let id = config.providerID { return providers.first { $0.id == id } }
        return providers.first { $0.baseURL.absoluteString == config.baseURL.absoluteString }
    }

    /// The Keychain account a config's key is read from (a preset's shared account when the config
    /// names none).
    public static func keyAccount(of config: EndpointConfig) -> String? {
        config.keychainAccount ?? config.provider?.keychainAccount
    }
}

public enum ProviderMigration {
    /// Endpoints set up before providers existed get a provider each (one per address and key), and
    /// every such config points at its provider. Configs that already name a provider are left to
    /// `ProviderSync`. Returns nil when nothing changes.
    public static func adoptEndpoints(_ settings: HunchSettings) -> HunchSettings? {
        var s = settings
        var changed = false
        func adopt(_ config: EndpointConfig?) -> EndpointConfig? {
            guard var config, config.providerID == nil else { return config }
            let kind = config.provider ?? .custom
            let account = ProviderAccount.keyAccount(of: config)
            // Same address and same key: a preset by its kind (one per kind), a custom server by its account.
            var provider = s.providers.first { candidate in
                guard candidate.baseURL.absoluteString == config.baseURL.absoluteString,
                      candidate.kind == kind else { return false }
                return kind != .custom || candidate.keychainAccount == account
            }
            if provider == nil {
                let created = ProviderAccount(kind: kind, baseURL: config.baseURL,
                                              keychainAccount: kind == .custom ? account : nil)
                s.providers.append(created)
                provider = created
            }
            if let provider {
                config.providerID = provider.id
                config.keychainAccount = provider.keychainAccount
                changed = true
            }
            return config
        }
        s.endpoint = adopt(s.endpoint)
        s.writeEndpoint = adopt(s.writeEndpoint)
        s.speechEndpoint = adopt(s.speechEndpoint)
        s.directPrompts = s.directPrompts.map { model in
            guard case .endpoint(let config) = model.source, let adopted = adopt(config) else { return model }
            var out = model
            out.source = .endpoint(adopted)
            return out
        }
        return changed ? s : nil
    }
}

/// Models picked from a provider follow it: when the provider's address or key account changes,
/// every config made from it changes too, and when the provider is removed, its features go back
/// to this Mac's model and its direct prompts are removed. Run after every change to
/// `providers` and at launch. Pure.
public enum ProviderSync {
    /// nil when nothing changes.
    public static func reconcile(_ settings: HunchSettings) -> HunchSettings? {
        var s = settings
        let providers = settings.providers
        /// .none: no provider id (left as is); .some(nil): its provider is gone.
        func follow(_ config: EndpointConfig) -> EndpointConfig?? {
            guard let id = config.providerID else { return .none }
            guard let provider = providers.first(where: { $0.id == id }) else { return .some(nil) }
            var out = config
            out.baseURL = provider.baseURL
            out.keychainAccount = provider.keychainAccount
            out.provider = provider.kind == .custom ? nil : provider.kind
            // A model picked while its provider was on this Mac doesn't go online because the address
            // was edited to a remote one: it has to be picked again (which asks for online use).
            // Moving to this Mac always takes effect.
            out.allowNonLoopback = config.allowNonLoopback && provider.isOnline
            return .some(out)
        }
        func slot(_ config: EndpointConfig?, _ engine: EngineKind) -> (EndpointConfig?, EngineKind) {
            guard let config, case .some(let followed) = follow(config) else { return (config, engine) }
            return followed.map { ($0, engine) } ?? (nil, .local)
        }
        (s.endpoint, s.engine) = slot(s.endpoint, s.engine)
        (s.writeEndpoint, s.writeEngine) = slot(s.writeEndpoint, s.writeEngine)
        (s.speechEndpoint, s.speechEngine) = slot(s.speechEndpoint, s.speechEngine)
        s.directPrompts = s.directPrompts.compactMap { model in
            guard case .endpoint(let config) = model.source, case .some(let followed) = follow(config) else {
                return model
            }
            guard let followed else { return nil }
            var out = model
            out.source = .endpoint(followed)
            return out
        }
        // A model command whose provider is gone goes back to this Mac's model (kept, unlike a
        // direct prompt, because its name and instruction still work).
        s.macros.commands = s.macros.commands.map { command in
            guard case .endpoint(let config) = command.source, case .some(let followed) = follow(config) else {
                return command
            }
            var out = command
            out.source = followed.map { .endpoint($0) } ?? .local
            return out
        }
        return s == settings ? nil : s
    }
}
