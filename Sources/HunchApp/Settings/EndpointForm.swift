import Foundation
import HunchCore
import HunchEndpoint
import HunchModels
import Observation
import SwiftUI

/// One model category's endpoint: a provider (Settings → Providers) and one of its models. Edits stay
/// in the draft until "Save". Keys belong to the providers.
@MainActor
@Observable
final class EndpointFormModel {
    let use: ModelUse
    var providerID: UUID?
    var modelName = ""
    var api: EndpointAPI
    let models = ModelListLoader()
    /// Switching this feature to an online model waits for the user's OK (`confirmOnline`).
    var confirmingOnline = false
    @ObservationIgnored private var onlineAction: (() -> Void)?
    private(set) var testResult: String?
    private(set) var testing = false
    private(set) var saveMessage: String?
    /// The sheet is open.
    var editing = false
    /// The sheet was opened by picking an endpoint that isn't set up yet: saving also selects it.
    @ObservationIgnored private var selectOnSave = false

    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private var testTask: Task<Void, Never>?
    @ObservationIgnored private let engineKey: WritableKeyPath<HunchSettings, EngineKind> & Sendable
    @ObservationIgnored private let configKey: WritableKeyPath<HunchSettings, EndpointConfig?> & Sendable

    init(settings: SettingsModel, use: ModelUse) {
        self.settings = settings
        self.use = use
        switch use {
        case .autocomplete: engineKey = \.engine; configKey = \.endpoint
        case .writing: engineKey = \.writeEngine; configKey = \.writeEndpoint
        case .speechToText: engineKey = \.speechEngine; configKey = \.speechEndpoint
        }
        api = use == .autocomplete ? .completions : .chatCompletions
        loadDraft()
    }

    /// The draft starts from what is saved (or the first provider).
    private func loadDraft() {
        if let config = saved {
            providerID = ProviderAccount.owning(config, in: providers)?.id
            modelName = config.model
            api = config.api
        } else {
            providerID = providers.first?.id
            modelName = ""
        }
    }

    var providers: [ProviderAccount] { settings.settings.providers }
    var provider: ProviderAccount? { providers.first { $0.id == providerID } }

    /// The heading.
    var title: String {
        switch use {
        case .autocomplete: "Language Model endpoint"
        case .writing: "Writing endpoint"
        case .speechToText: "Speech to text endpoint"
        }
    }

    var saved: EndpointConfig? { settings.settings[keyPath: configKey] }
    var isSaved: Bool { saved != nil }
    /// The category uses this endpoint.
    var isSelected: Bool { settings.settings[keyPath: engineKey] == .endpoint }

    /// e.g. "claude-sonnet-4-5 at Anthropic", or "Not set up".
    var summary: String {
        guard let saved else { return "Not set up" }
        let place = ProviderAccount.owning(saved, in: providers)?.name ?? saved.baseURL.host ?? saved.baseURL.absoluteString
        return saved.model.isEmpty ? place : "\(saved.model) at \(place)"
    }

    /// The feature uses an endpoint that isn't on this Mac.
    var isOnlineInUse: Bool { isSelected && saved.map { !EndpointHost.isLoopback($0.baseURL) } ?? false }

    /// What switching this feature online sends, for the confirmation.
    var onlineWarning: String {
        let place = provider?.name ?? saved.flatMap { ProviderAccount.owning($0, in: providers)?.name } ?? "the server"
        let what = switch use {
        case .autocomplete: "the text before the caret in every text box you type in (as you type), and the paragraph Write for me works on and your dictation for cleanup when there's no writing model of its own"
        case .writing: "the paragraph or selection Write for me works on, each time you use it, and your dictation for cleanup"
        case .speechToText: "nothing yet (speech to text runs on this Mac)"
        }
        return "Hunch will send \(what) to \(place). Passwords, keys and other secrets it spots are masked "
            + "first; screen text, clipboard and the text after the caret stay on this Mac."
    }

    func confirmOnline() {
        let action = onlineAction
        onlineAction = nil
        confirmingOnline = false
        action?()
    }

    func cancelOnline() {
        onlineAction = nil
        confirmingOnline = false
    }

    /// Picking the Endpoint row: selects it when saved, otherwise opens the sheet to set it up first.
    func choose() {
        if let saved {
            let action = { [self] in settings.set(engineKey, to: .endpoint) }
            if !EndpointHost.isLoopback(saved.baseURL), !isOnlineInUse {
                onlineAction = action
                confirmingOnline = true
            } else {
                action()
            }
        } else {
            selectOnSave = true
            configure()
        }
    }

    /// Picking one of the category's local models.
    func chooseLocal() {
        if isSelected { settings.set(engineKey, to: .local) }
    }

    func configure() {
        saveMessage = nil
        testResult = nil
        loadDraft()
        editing = true
    }

    func close() {
        selectOnSave = false
        testTask?.cancel()
        testing = false
        editing = false
    }

    /// Why the draft can't be saved, or nil.
    var validationProblem: String? {
        if provider == nil { return providers.isEmpty ? "Add a provider first." : "Choose a provider." }
        if modelName.trimmingCharacters(in: .whitespaces).isEmpty { return "Choose a model." }
        do {
            _ = try draftConfig()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func draftConfig() throws -> EndpointConfig {
        guard let provider else { throw EndpointError.invalidURL }
        let config = provider.config(model: modelName.trimmingCharacters(in: .whitespacesAndNewlines), api: api,
                                     timeoutSeconds: max(saved?.timeoutSeconds ?? 0, provider.isOnline ? 20 : 10))
        try EndpointURLPolicy.validate(config.baseURL, allowNonLoopback: config.allowNonLoopback)
        return config
    }

    func save() {
        let config: EndpointConfig
        do {
            config = try draftConfig()
        } catch {
            saveMessage = error.localizedDescription
            return
        }
        let commit = { [self] in
            settings.set(configKey, to: config)
            if selectOnSave {
                settings.set(engineKey, to: .endpoint)
                selectOnSave = false
            }
            saveMessage = "Saved."
        }
        // Only asks when the save turns this feature online (selected now, or selected by this save).
        if isSelected || selectOnSave {
            let wasOnline = saved.map { !EndpointHost.isLoopback($0.baseURL) } ?? false
            let goesOnline = config.allowNonLoopback && (!wasOnline || saved?.baseURL.host != config.baseURL.host)
            if goesOnline {
                onlineAction = commit
                confirmingOnline = true
                return
            }
        }
        commit()
    }

    func removeEndpoint() {
        settings.set(configKey, to: nil)
        if isSelected { settings.set(engineKey, to: .local) }
        saveMessage = "Endpoint removed."
    }

    /// Runs one tiny completion against the draft configuration.
    func testConnection() {
        testTask?.cancel()
        let config: EndpointConfig
        do {
            config = try draftConfig()
        } catch {
            testResult = error.localizedDescription
            return
        }
        testing = true
        testResult = nil
        testTask = Task { [weak self] in
            let outcome = await Self.probe(config)
            guard let self, !Task.isCancelled else { return }
            self.testing = false
            self.testResult = outcome
        }
    }

    nonisolated private static func probe(_ config: EndpointConfig) async -> String {
        let engine = EndpointCompletionEngine(config: config)
        let app = AppIdentity(bundleID: "local.hunch.connection-test", pid: 0, localizedName: nil)
        let context = TextContext(app: app, field: FieldID(pid: 0, elementHash: 0, generation: 0),
                                  before: "The quick brown fox jumps over the", after: "", contentSignature: 0)
        var decode = DecodeConfig()
        decode.maxWords = 2
        decode.minWords = 1
        let input = PromptInput(before: context.before, maxWords: 2)
        let request = CompletionRequest(id: RequestID(1), context: context, input: input, decode: decode)
        do {
            let result = try await engine.complete(request) { _ in }
            if case .show = result.outcome { return "OK: the endpoint answered with a suggestion." }
            return "OK: the endpoint answered (the reply was filtered out, which is fine for a test)."
        } catch let error as EndpointError {
            return DirectPromptController.describe(error)
        } catch is CancellationError {
            return "Test cancelled."
        } catch {
            return "The endpoint test failed: \(error.localizedDescription)"
        }
    }
}

/// The "Configure…" sheet for one category's endpoint: provider and model.
struct EndpointSheet: View {
    @Bindable var model: EndpointFormModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ProviderModelPicker(providers: model.providers, providerID: $model.providerID,
                                        modelName: $model.modelName, includesLocal: false, loader: model.models)
                    if model.provider?.kind == .custom {
                        Picker("API", selection: $model.api) {
                            Text("Text completions (/completions)").tag(EndpointAPI.completions)
                            Text("Chat (/chat/completions)").tag(EndpointAPI.chatCompletions)
                        }
                    }
                    HStack {
                        Button("Save") { model.save() }.disabled(model.validationProblem != nil)
                        Button("Test Connection") { model.testConnection() }
                            .disabled(model.validationProblem != nil || model.testing)
                        if model.testing { ProgressView().controlSize(.small) }
                        Spacer()
                        if model.isSaved { Button("Remove", role: .destructive) { model.removeEndpoint() } }
                    }
                    if let problem = model.validationProblem {
                        Text(problem).font(.caption).foregroundStyle(.secondary)
                    }
                    if let message = model.saveMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
                    if let result = model.testResult { Text(result).font(.caption).textSelection(.enabled) }
                } header: {
                    Text(model.title)
                } footer: {
                    if model.provider?.isOnline == true {
                        FooterText("This provider isn't on this Mac: what this feature reads goes to it. Secrets "
                                   + "are masked, and screen text, clipboard and the text after the caret aren't sent.")
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { model.close() }.keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 520, height: 360)
        .confirmationDialog("Use an online model?", isPresented: $model.confirmingOnline) {
            Button("Use Online Model") { model.confirmOnline() }
            Button("Cancel", role: .cancel) { model.cancelOnline() }
        } message: {
            Text(model.onlineWarning)
        }
    }
}
