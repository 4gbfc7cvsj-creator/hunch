import Foundation
import HunchCore
import HunchEndpoint
import Observation
import SwiftUI

/// One direct-prompt model being added or edited: a name, a prefix, and a provider and model (or
/// the local model). Edits stay in the draft until Save.
@MainActor
@Observable
final class PromptModelForm: Identifiable {
    let id: UUID
    let isNew: Bool
    var name: String
    var prefix: String
    /// nil = the local model.
    var providerID: UUID?
    var modelName: String
    let models = ModelListLoader()
    private(set) var testResult: String?
    private(set) var testing = false

    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private var testTask: Task<Void, Never>?

    init(settings: SettingsModel, editing existing: PromptModel?) {
        self.settings = settings
        id = existing?.id ?? UUID()
        isNew = existing == nil
        name = existing?.name ?? ""
        prefix = existing?.prefix ?? (settings.settings.directPrompts.isEmpty ? "$\\" : "")
        switch existing?.source {
        case .endpoint(let config)?:
            providerID = ProviderAccount.owning(config, in: settings.settings.providers)?.id
            modelName = config.model
        case .local?, nil:
            providerID = existing == nil ? settings.settings.providers.first?.id : nil
            modelName = ""
        }
    }

    var providers: [ProviderAccount] { settings.settings.providers }
    var provider: ProviderAccount? { providers.first { $0.id == providerID } }

    private var otherPrefixes: [String] {
        settings.settings.directPrompts.filter { $0.id != id }.map(\.prefix)
    }

    var prefixProblem: String? { DirectPromptTrigger.problem(with: prefix, others: otherPrefixes) }

    /// Why the draft can't be saved, or nil.
    var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give it a name." }
        if let prefixProblem { return prefixProblem }
        guard provider != nil else { return nil }
        if modelName.trimmingCharacters(in: .whitespaces).isEmpty { return "Choose a model." }
        return nil
    }

    func draftConfig() -> EndpointConfig? {
        provider?.config(model: modelName.trimmingCharacters(in: .whitespacesAndNewlines), timeoutSeconds: 120)
    }

    /// Saves the draft; false when it can't be saved.
    @discardableResult
    func save() -> Bool {
        guard problem == nil else { return false }
        let source: PromptModel.Source = draftConfig().map { .endpoint($0) } ?? .local
        let model = PromptModel(id: id, name: name.trimmingCharacters(in: .whitespaces),
                                prefix: prefix.trimmingCharacters(in: .whitespaces), source: source)
        var list = settings.settings.directPrompts
        if let index = list.firstIndex(where: { $0.id == id }) { list[index] = model } else { list.append(model) }
        settings.set(\.directPrompts, to: list)
        return true
    }

    /// Sends a one-line prompt to the draft's model.
    func test() {
        testTask?.cancel()
        guard let config = draftConfig() else { return }
        testing = true
        testResult = nil
        testTask = Task { [weak self] in
            let chat = EndpointChat(config: config)
            let outcome: String
            do {
                let answer = try await chat.chat([ChatTurn(.user, "Reply with the single word OK.")]) { _ in }
                outcome = answer.isEmpty ? "The model answered with nothing." : "OK: the model answered."
            } catch {
                outcome = DirectPromptController.describe(error)
            }
            guard let self, !Task.isCancelled else { return }
            self.testing = false
            self.testResult = outcome
        }
    }

    func close() {
        testTask?.cancel()
    }
}

/// Settings → Performance & Models → Direct Prompts: the models a typed prefix sends prompts to.
struct DirectPromptsSection: View {
    let settings: SettingsModel
    @State private var editing: PromptModelForm?

    var body: some View {
        Section {
            ForEach(settings.settings.directPrompts) { model in
                HStack {
                    VStack(alignment: .leading) {
                        HStack(spacing: 6) {
                            Text(model.name)
                            if model.isOnline { OnlineBadge() }
                        }
                        Text(Self.detail(model)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(model.prefix.isEmpty ? "no prefix" : model.prefix)
                        .font(.body.monospaced())
                        .foregroundStyle(model.prefix.isEmpty ? .secondary : .primary)
                    Button("Edit…") { editing = PromptModelForm(settings: settings, editing: model) }
                    Button(role: .destructive) {
                        settings.set(\.directPrompts, to: settings.settings.directPrompts.filter { $0.id != model.id })
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove")
                }
            }
            Button("Add Model…") { editing = PromptModelForm(settings: settings, editing: nil) }
                .searchAnchor("model.directPrompts")
        } header: {
            SettingLabel("Direct Prompts", info: "Type a model's prefix, then a prompt, and press Tab: the prompt goes "
                         + "to that model exactly as you typed it, with nothing added (no text from the text box or "
                         + "screen). The answer opens in a panel, where you can ask follow-ups, then Insert it in "
                         + "place of the prefix and prompt.")
        } footer: {
            FooterText("Tips: Pick prefixes you never type otherwise, and that the apps you use don't treat as "
                       + "commands. Escape hides the Ask hint for that prompt.")
        }
        .sheet(item: $editing, onDismiss: { editing?.close() }) { form in
            PromptModelSheet(form: form, done: { editing = nil })
        }
    }

    static func detail(_ model: PromptModel) -> String {
        switch model.source {
        case .local: return "Local model"
        case .endpoint(let config):
            let place = config.provider?.displayName ?? config.baseURL.host ?? config.baseURL.absoluteString
            return config.model.isEmpty ? place : "\(config.model) at \(place)"
        }
    }
}

/// Add or edit one direct-prompt model.
struct PromptModelSheet: View {
    @Bindable var form: PromptModelForm
    var done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $form.name, prompt: Text("e.g. Claude"))
                    LabeledContent {
                        TextField("", text: $form.prefix, prompt: Text("e.g. $\\")).labelsHidden()
                            .font(.body.monospaced())
                    } label: {
                        SettingLabel("Prefix", info: "Typed before a prompt to send it to this model. At least one "
                                     + "symbol, no spaces. Leave it empty to keep the model without using it.")
                    }
                    if let problem = form.prefixProblem { Text(problem).font(.caption).foregroundStyle(.red) }
                    ProviderModelPicker(providers: form.providers, providerID: $form.providerID,
                                        modelName: $form.modelName, includesLocal: true,
                                        localDetail: "Write for me's model", loader: form.models)
                    if form.provider != nil {
                        HStack {
                            Button("Test") { form.test() }.disabled(form.testing || form.problem != nil)
                            if form.testing { ProgressView().controlSize(.small) }
                            if let result = form.testResult { Text(result).font(.caption).textSelection(.enabled) }
                        }
                    }
                } header: {
                    Text(form.isNew ? "New direct prompt model" : "Direct prompt model")
                } footer: {
                    if form.provider == nil {
                        FooterText("Local uses Write for me's model: the writing model when it has its own, else "
                                   + "the Language Model. It needs to be an instruct (chat) model.")
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if let problem = form.problem, form.prefixProblem == nil {
                    Text(problem).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { done() }.keyboardShortcut(.cancelAction)
                Button("Save") { if form.save() { done() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(form.problem != nil)
            }
            .padding()
        }
        .frame(width: 520, height: 400)
    }
}
