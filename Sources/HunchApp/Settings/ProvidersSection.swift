import Foundation
import HunchCore
import HunchEndpoint
import Observation
import SwiftUI

/// Adding or editing one provider: which service (or a custom server's address) and its API key.
/// The key goes straight to the Keychain and is never read back into the UI.
@MainActor
@Observable
final class ProviderForm: Identifiable {
    let id: UUID
    let isNew: Bool
    private(set) var kind: EndpointProvider
    var customName: String
    var baseURL: String
    var keyDraft = ""
    private(set) var hasStoredKey = false
    private(set) var checkResult: String?
    private(set) var checking = false

    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let keys = KeychainKeyStore()

    init(settings: SettingsModel, editing existing: ProviderAccount?) {
        self.settings = settings
        id = existing?.id ?? UUID()
        isNew = existing == nil
        let first = Self.addable(settings.settings.providers).first ?? .custom
        kind = existing?.kind ?? first
        customName = existing?.customName ?? ""
        baseURL = existing?.baseURL.absoluteString ?? first.baseURL?.absoluteString ?? "http://127.0.0.1:11434/v1"
        hasStoredKey = keys.hasKey(forAccount: account)
    }

    /// Presets not set up yet, then a custom server (any number of those).
    static func addable(_ providers: [ProviderAccount]) -> [EndpointProvider] {
        EndpointProvider.allCases.filter { kind in kind != .custom && !providers.contains { $0.kind == kind } }
            + [.custom]
    }

    var choices: [EndpointProvider] { isNew ? Self.addable(settings.settings.providers) : [kind] }

    func choose(_ chosen: EndpointProvider) {
        guard isNew, chosen != kind else { return }
        kind = chosen
        baseURL = chosen.baseURL?.absoluteString ?? "http://127.0.0.1:11434/v1"
        checkResult = nil
        hasStoredKey = keys.hasKey(forAccount: account)
    }

    private var existing: ProviderAccount? { settings.settings.providers.first { $0.id == id } }

    private var account: String {
        existing?.keychainAccount ?? kind.keychainAccount ?? "provider.custom.\(id.uuidString)"
    }

    func draft() throws -> ProviderAccount {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = kind.baseURL ?? URL(string: trimmed), !trimmed.isEmpty || kind != .custom else {
            throw EndpointError.invalidURL
        }
        try EndpointURLPolicy.validate(url, allowNonLoopback: !EndpointHost.isLoopback(url))
        return ProviderAccount(id: id, kind: kind, customName: customName.trimmingCharacters(in: .whitespaces),
                               baseURL: url, keychainAccount: account)
    }

    /// An existing provider's address now points at another server: its stored key isn't sent
    /// there (not by Check, not after Save) until a key is typed for it.
    var movedHost: Bool {
        guard let existing, let draft = try? draft() else { return false }
        return Self.origin(existing.baseURL) != Self.origin(draft.baseURL)
    }

    static func origin(_ url: URL) -> String {
        "\(url.scheme?.lowercased() ?? "")://\(url.host?.lowercased() ?? ""):\(url.port.map(String.init) ?? "")"
    }

    var problem: String? {
        do { _ = try draft() } catch { return error.localizedDescription }
        if movedHost, hasStoredKey, keyDraft.trimmingCharacters(in: .whitespaces).isEmpty {
            return "The address changed: paste the key for the new server, or delete the stored key."
        }
        if kind != .custom, !hasStoredKey, keyDraft.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Paste your \(kind.displayName) API key."
        }
        return nil
    }

    /// Stores the key (if one was typed) and saves the provider. Models picked from it follow it: the
    /// new address and key (`ProviderSync`).
    @discardableResult
    func save() -> Bool {
        guard problem == nil, let provider = try? draft() else { return false }
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            guard keys.setAPIKey(key, forAccount: provider.keychainAccount) else {
                checkResult = "The Keychain refused to store the key."
                return false
            }
            keyDraft = ""
            hasStoredKey = true
        }
        var list = settings.settings.providers
        if let index = list.firstIndex(where: { $0.id == id }) { list[index] = provider } else { list.append(provider) }
        settings.setProviders(list)
        return true
    }

    func deleteKey() {
        if keys.deleteAPIKey(forAccount: account) { hasStoredKey = false }
    }

    /// Lists the provider's models with the draft address and key: proves both work.
    func check() {
        guard let provider = try? draft() else { return }
        let typed = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        // The stored key goes only to the address it was stored for.
        let key = !typed.isEmpty ? typed : movedHost ? nil : keys.apiKey(forAccount: provider.keychainAccount)
        checking = true
        checkResult = nil
        Task { [weak self] in
            let result: String
            do {
                let names = try await EndpointModelList.fetch(baseURL: provider.baseURL, provider: provider.kind, key: key)
                result = names.isEmpty ? "Connected, but it listed no models." : "Connected: \(names.count) models."
            } catch {
                result = DirectPromptController.describe(error)
            }
            guard let self else { return }
            self.checking = false
            self.checkResult = result
        }
    }
}

/// Settings → Performance & Models → Providers: services and servers set up once with their keys,
/// then picked by name for the Language Model, Writing and Direct Prompts.
struct ProvidersSection: View {
    let settings: SettingsModel
    @State private var editing: ProviderForm?
    @State private var removing: ProviderAccount?

    var body: some View {
        Section {
            ForEach(settings.settings.providers) { provider in
                HStack {
                    VStack(alignment: .leading) {
                        HStack(spacing: 6) {
                            Text(provider.name)
                            if provider.isOnline { OnlineBadge() }
                        }
                        Text(Self.detail(provider)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Edit…") { editing = ProviderForm(settings: settings, editing: provider) }
                    Button(role: .destructive) { removing = provider } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove")
                }
            }
            Button("Add Provider…") { editing = ProviderForm(settings: settings, editing: nil) }
                .searchAnchor("model.providers")
        } header: {
            SettingLabel("Providers", info: "Online services and model servers Hunch can use, each with its API key "
                         + "(kept in your Keychain). Add one here, then pick it and a model for the Language "
                         + "Model, Writing, or Macros (Ask a Model and model commands).")
        }
        .sheet(item: $editing) { form in ProviderSheet(form: form, done: { editing = nil }) }
        .confirmationDialog("Remove \(removing?.name ?? "this provider")?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) {
                if let removing { remove(removing) }
                removing = nil
            }
        } message: {
            Text("Its key is deleted. Features and model commands using it go back to this Mac's model, and its Ask a Model entries are removed.")
        }
    }

    private func remove(_ provider: ProviderAccount) {
        _ = KeychainKeyStore().deleteAPIKey(forAccount: provider.keychainAccount)
        settings.setProviders(settings.settings.providers.filter { $0.id != provider.id })
    }

    static func detail(_ provider: ProviderAccount) -> String {
        let hasKey = KeychainKeyStore().hasKey(forAccount: provider.keychainAccount)
        let place = provider.kind == .custom
            ? (provider.isOnline ? provider.baseURL.host ?? "" : "On this Mac (\(provider.baseURL.host ?? "localhost"))")
            : "Online service"
        return place + (hasKey ? " · key stored" : provider.kind == .custom ? "" : " · no key")
    }
}

/// Add or edit a provider.
struct ProviderSheet: View {
    @Bindable var form: ProviderForm
    var done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(form.isNew ? "Add provider" : form.kind == .custom ? "Custom server" : form.kind.displayName) {
                    if form.isNew {
                        Picker("Provider", selection: Binding(get: { form.kind }, set: { form.choose($0) })) {
                            ForEach(form.choices) { Text($0.displayName).tag($0) }
                        }
                    }
                    if form.kind == .custom {
                        TextField("Name", text: $form.customName, prompt: Text("e.g. Ollama"))
                        LabeledContent {
                            TextField("", text: $form.baseURL, prompt: Text("http://127.0.0.1:11434/v1")).labelsHidden()
                        } label: {
                            SettingLabel("Base URL", info: "Any OpenAI-compatible server: one on this Mac (localhost), "
                                         + "or an https address.")
                        }
                    }
                    LabeledContent {
                        SecureField("", text: $form.keyDraft,
                                    prompt: Text(form.hasStoredKey ? "Stored. Paste a new key to replace it" : ""))
                            .labelsHidden()
                    } label: {
                        Text(form.kind == .custom ? "API key (optional)" : "API key")
                    }
                    if form.hasStoredKey {
                        Button("Delete Key", role: .destructive) { form.deleteKey() }
                    }
                    if let page = form.kind.keyPage {
                        Link("Get a \(form.kind.displayName) key", destination: page).font(.caption)
                    }
                    HStack {
                        Button("Check") { form.check() }.disabled(form.checking || (try? form.draft()) == nil)
                        if form.checking { ProgressView().controlSize(.small) }
                        if let result = form.checkResult { Text(result).font(.caption).textSelection(.enabled) }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if let problem = form.problem { Text(problem).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel", role: .cancel) { done() }.keyboardShortcut(.cancelAction)
                Button(form.isNew ? "Add" : "Save") { if form.save() { done() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(form.problem != nil)
            }
            .padding()
        }
        .frame(width: 520, height: 360)
    }
}

/// A provider's model list, fetched when the provider is picked.
@MainActor
@Observable
final class ModelListLoader {
    private(set) var names: [String] = []
    private(set) var message: String?
    private(set) var loading = false
    @ObservationIgnored private var loadedFor: UUID?
    @ObservationIgnored private var task: Task<Void, Never>?

    func load(_ provider: ProviderAccount?, force: Bool = false) {
        guard let provider else {
            task?.cancel()
            names = []
            message = nil
            loading = false
            loadedFor = nil
            return
        }
        guard force || loadedFor != provider.id else { return }
        loadedFor = provider.id
        task?.cancel()
        names = []
        message = nil
        loading = true
        let key = KeychainKeyStore().apiKey(forAccount: provider.keychainAccount)
        task = Task { [weak self] in
            let outcome: Result<[String], any Error>
            do {
                outcome = .success(try await EndpointModelList.fetch(baseURL: provider.baseURL, provider: provider.kind,
                                                                     key: key))
            } catch {
                outcome = .failure(error)
            }
            guard let self, !Task.isCancelled else { return }
            self.loading = false
            switch outcome {
            case .success(let list):
                self.names = list
                self.message = list.isEmpty ? "The provider listed no models: type the name." : nil
            case .failure(let error):
                let why = (error as? EndpointError)?.errorDescription ?? error.localizedDescription
                self.message = "Couldn't list models (\(why)). Type the name instead."
            }
        }
    }
}

/// Provider and model: the provider from Settings → Providers (and Local, where it applies), the
/// model from its list or typed.
struct ProviderModelPicker: View {
    let providers: [ProviderAccount]
    /// nil = Local, when `includesLocal`.
    @Binding var providerID: UUID?
    @Binding var modelName: String
    var includesLocal: Bool
    var localDetail: String = "This Mac's model"
    @Bindable var loader: ModelListLoader

    private var selected: ProviderAccount? { providers.first { $0.id == providerID } }

    var body: some View {
        Picker(selection: $providerID) {
            if includesLocal { Text("Local (\(localDetail))").tag(UUID?.none) }
            if !includesLocal, providerID == nil { Text("Choose…").tag(UUID?.none) }
            ForEach(providers) { Text($0.name).tag(UUID?.some($0.id)) }
        } label: {
            SettingLabel("Provider", info: "Add providers and their API keys in Performance & Models → Providers.")
        }
        .onChange(of: providerID) {
            modelName = ""
            loader.load(selected)
        }
        .onAppear { loader.load(selected) }
        if providers.isEmpty {
            Text("No providers yet: add one in Performance & Models → Providers.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let selected {
            HStack {
                TextField("Model", text: $modelName, prompt: Text(selected.kind.modelHint))
                if !loader.names.isEmpty {
                    Menu("Choose") {
                        ForEach(loader.names, id: \.self) { name in Button(name) { modelName = name } }
                    }
                    .fixedSize()
                }
                if loader.loading { ProgressView().controlSize(.small) }
                Button {
                    loader.load(selected, force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("List the models again")
            }
            if let message = loader.message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
