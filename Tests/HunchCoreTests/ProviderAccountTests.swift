import Foundation
import Testing
@testable import HunchCore

@Suite struct ProviderAccountTests {
    @Test func presetUsesItsSharedKeyAndChat() throws {
        let anthropic = try #require(ProviderAccount.preset(.anthropic))
        #expect(anthropic.keychainAccount == "provider.anthropic")
        #expect(anthropic.isOnline)
        let config = anthropic.config(model: "m", api: .completions)
        #expect(config.api == .chatCompletions)
        #expect(config.allowNonLoopback)
        #expect(config.providerID == anthropic.id)
        #expect(config.keychainAccount == "provider.anthropic")
        #expect(config.provider == .anthropic)
    }

    @Test func customServerKeepsItsAPIAndOwnKey() {
        let server = ProviderAccount(kind: .custom, customName: "Ollama", baseURL: URL(string: "http://127.0.0.1:11434/v1")!)
        #expect(server.name == "Ollama")
        #expect(!server.isOnline)
        #expect(server.keychainAccount.hasPrefix("provider.custom."))
        let config = server.config(model: "llama3", api: .completions)
        #expect(config.api == .completions)
        #expect(!config.allowNonLoopback)
        #expect(config.provider == nil)
    }

    @Test func migrationGivesOldEndpointsAProvider() throws {
        var s = HunchSettings()
        s.endpoint = EndpointConfig(baseURL: URL(string: "http://127.0.0.1:11434/v1")!, model: "a",
                                    keychainAccount: "endpoint")
        s.writeEndpoint = EndpointConfig(baseURL: URL(string: "http://127.0.0.1:11434/v1")!, model: "b",
                                         api: .chatCompletions, keychainAccount: "endpoint")
        let remote = EndpointConfig(baseURL: URL(string: "https://api.deepseek.com/v1")!, model: "deepseek-chat",
                                    api: .chatCompletions, allowNonLoopback: true, provider: .deepSeek)
        s.directPrompts = [PromptModel(name: "D", prefix: "$d\\", source: .endpoint(remote)),
                           PromptModel(name: "L", prefix: "$\\", source: .local)]
        let migrated = try #require(ProviderMigration.adoptEndpoints(s))
        #expect(migrated.providers.count == 2)
        let local = try #require(migrated.providers.first { $0.kind == .custom })
        #expect(local.keychainAccount == "endpoint")  // the old key stays where it is
        #expect(migrated.endpoint?.providerID == local.id)
        #expect(migrated.writeEndpoint?.providerID == local.id)
        let deep = try #require(migrated.providers.first { $0.kind == .deepSeek })
        #expect(deep.keychainAccount == "provider.deepSeek")
        guard case .endpoint(let config) = migrated.directPrompts[0].source else { Issue.record("not endpoint"); return }
        #expect(config.providerID == deep.id)
        #expect(migrated.directPrompts[1].source == .local)
        // Runs once: a second pass changes nothing.
        #expect(ProviderMigration.adoptEndpoints(migrated) == nil)
    }

    @Test func nothingToMigrate() {
        #expect(ProviderMigration.adoptEndpoints(HunchSettings()) == nil)
    }

    // MARK: models follow their provider (crunch job 62: review M1, M2, S4)

    private func setUp() -> (HunchSettings, ProviderAccount, ProviderAccount) {
        let openAI = ProviderAccount.preset(.openAI)!
        let server = ProviderAccount(kind: .custom, customName: "Box", baseURL: URL(string: "https://old.example.com/v1")!)
        var s = HunchSettings()
        s.providers = [openAI, server]
        s.engine = .endpoint
        s.endpoint = openAI.config(model: "gpt")
        s.useWritingModel = true
        s.writeEngine = .endpoint
        s.writeEndpoint = server.config(model: "w")
        s.directPrompts = [PromptModel(name: "Ask", prefix: "$a\\", source: .endpoint(openAI.config(model: "gpt"))),
                           PromptModel(name: "Box", prefix: "$b\\", source: .endpoint(server.config(model: "w"))),
                           PromptModel(name: "Local", prefix: "$\\", source: .local)]
        return (s, openAI, server)
    }

    @Test func removingAProviderSendsItsFeaturesBackToThisMac() throws {
        var (s, openAI, server) = setUp()
        s.providers.removeAll { $0.id == openAI.id }
        let synced = try #require(ProviderSync.reconcile(s))
        #expect(synced.engine == .local)
        #expect(synced.endpoint == nil)
        #expect(synced.writeEngine == .endpoint)  // the other provider's model is untouched
        #expect(synced.writeEndpoint?.providerID == server.id)
        #expect(synced.directPrompts.map(\.name) == ["Box", "Local"])
        #expect(ProviderSync.reconcile(synced) == nil)
        // And the launch migration doesn't bring it back.
        #expect(ProviderMigration.adoptEndpoints(synced) == nil)
    }

    @Test func aConfigWhoseProviderIsGoneIsNotAdoptedAgain() {
        var (s, openAI, _) = setUp()
        s.providers.removeAll { $0.id == openAI.id }
        // A settings file with a dangling provider id: the migration leaves it to ProviderSync.
        #expect(ProviderMigration.adoptEndpoints(s) == nil)
        #expect(ProviderAccount.owning(s.endpoint!, in: s.providers) == nil)
    }

    @Test func editingAProviderAddressMovesItsModels() throws {
        var (s, _, server) = setUp()
        var moved = server
        moved.baseURL = URL(string: "https://new.example.com/v1")!
        s.providers = s.providers.map { $0.id == server.id ? moved : $0 }
        let synced = try #require(ProviderSync.reconcile(s))
        #expect(synced.writeEndpoint?.baseURL.host == "new.example.com")
        #expect(synced.writeEndpoint?.allowNonLoopback == true)
        #expect(synced.writeEndpoint?.model == "w")
        guard case .endpoint(let config) = synced.directPrompts[1].source else { Issue.record("not endpoint"); return }
        #expect(config.baseURL.host == "new.example.com")
        #expect(synced.endpoint?.baseURL.host == "api.openai.com")  // other provider untouched
    }

    @Test func movingAProviderToThisMacTakesEffectButLocalDoesNotGoOnline() throws {
        var (s, _, server) = setUp()
        var local = server
        local.baseURL = URL(string: "http://127.0.0.1:11434/v1")!
        s.providers = s.providers.map { $0.id == server.id ? local : $0 }
        let toLocal = try #require(ProviderSync.reconcile(s))
        #expect(toLocal.writeEndpoint?.baseURL.host == "127.0.0.1")
        #expect(toLocal.writeEndpoint?.allowNonLoopback == false)
        // Back to a remote address: the model picked while local stays refused until picked again.
        var back = toLocal
        back.providers = back.providers.map { $0.id == server.id ? server : $0 }
        let toRemote = try #require(ProviderSync.reconcile(back))
        #expect(toRemote.writeEndpoint?.baseURL.host == "old.example.com")
        #expect(toRemote.writeEndpoint?.allowNonLoopback == false)
    }

    @Test func migrationKeepsTwoKeysAtOneAddressApart() throws {
        let url = URL(string: "http://127.0.0.1:8080/v1")!
        var s = HunchSettings()
        s.endpoint = EndpointConfig(baseURL: url, model: "a", keychainAccount: "endpoint")
        s.writeEndpoint = EndpointConfig(baseURL: url, model: "b", api: .chatCompletions, keychainAccount: "endpoint.write")
        s.speechEndpoint = EndpointConfig(baseURL: url, model: "c")
        let migrated = try #require(ProviderMigration.adoptEndpoints(s))
        #expect(migrated.providers.count == 3)
        #expect(migrated.endpoint?.keychainAccount == "endpoint")
        #expect(migrated.writeEndpoint?.keychainAccount == "endpoint.write")
        #expect(migrated.endpoint?.providerID != migrated.writeEndpoint?.providerID)
        // The keyless one gets its own provider (and its own, empty, account).
        #expect(migrated.speechEndpoint?.providerID != migrated.endpoint?.providerID)
        #expect(ProviderMigration.adoptEndpoints(migrated) == nil)
    }
}
