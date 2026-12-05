import Foundation
import HunchCore
import HunchEndpoint
import Observation
import SwiftUI

/// One Ask-a-model entry being added or edited: a name, the macro name typed after the trigger, and
/// a provider and model (or the local model). Edits stay in the draft until Save.
@MainActor
@Observable
final class PromptModelForm: Identifiable {
    let id: UUID
    let isNew: Bool
    var name: String
    /// Typed after the Ask trigger (`/claude …`).
    var command: String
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
        command = existing?.command ?? ""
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

    /// Names on the same trigger: other Ask models, and snippets and model commands that share it.
    private var takenNames: [String] {
        MacroNames.names(on: settings.settings.macros.trigger(for: .ask), in: settings.settings.macros,
                         asks: settings.settings.directPrompts, exceptID: id)
    }

    /// The name typed, or one made from the display name while it is left empty.
    var effectiveCommand: String {
        let typed = command.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? PromptModel.commandName(from: name) : typed
    }

    var nameProblem: String? {
        name.trimmingCharacters(in: .whitespaces).isEmpty ? nil
            : MacroNames.problem(effectiveCommand, taken: takenNames)
    }

    /// Why the draft can't be saved, or nil.
    var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give it a name." }
        if let nameProblem { return nameProblem }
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
        let model = PromptModel(id: id, name: name.trimmingCharacters(in: .whitespaces), source: source,
                                command: effectiveCommand)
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

/// Settings → Macros → Category → Ask a model, when open: models a typed name sends a prompt to
/// (`/claude what's…`).
struct DirectPromptsRows: View {
    let settings: SettingsModel
    @State private var editing: PromptModelForm?

    private var trigger: String { settings.settings.macros.trigger(for: .ask) }

    static func info(trigger: String) -> String {
        "Type the trigger and a model's name, then a prompt, and press Tab "
            + "(e.g. \(trigger)claude what's a good title?). The prompt goes to that model exactly as "
            + "you typed it, with nothing added (no other text from the text box or screen). The answer "
            + "opens in a panel, where you can ask follow-ups, then Insert it in place of what you typed."
    }

    var body: some View {
        Group {
            ForEach(settings.settings.directPrompts) { model in
                // Laid out like the model commands above: what you type first, then what it is.
                HStack {
                    Text(model.command.isEmpty ? "no name" : trigger + model.command)
                        .font(.body.monospaced())
                        .foregroundStyle(model.command.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                        .fixedSize()
                    Text(model.name).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        if model.isOnline { OnlineBadge() }
                        Text(Self.detail(model)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            .truncationMode(.middle)
                    }
                    // The description gives way before the model's name does.
                    .layoutPriority(-2)
                    Button("Edit…") { editing = PromptModelForm(settings: settings, editing: model) }
                    Button(role: .destructive) {
                        settings.set(\.directPrompts, to: settings.settings.directPrompts.filter { $0.id != model.id })
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove")
                }
                .padding(.top, model.id == settings.settings.directPrompts.first?.id ? MacrosPane.firstRowGap : 0)
            }
            HStack {
                Spacer()
                Button("Add Model…") { editing = PromptModelForm(settings: settings, editing: nil) }
            }
            .padding(.top, settings.settings.directPrompts.isEmpty ? MacrosPane.firstRowGap : 0)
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
                        TextField("", text: $form.command, prompt: Text(form.effectiveCommand.isEmpty ? "e.g. claude"
                                                                        : form.effectiveCommand)).labelsHidden()
                            .font(.body.monospaced())
                    } label: {
                        SettingLabel("Macro name", info: "Typed after the trigger, before a prompt, to send it to "
                                     + "this model. Letters, digits, - and _. Left empty, it's made from the name.")
                    }
                    if let problem = form.nameProblem { Text(problem).font(.caption).foregroundStyle(.red) }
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
                    Text(form.isNew ? "New model to ask" : "Model to ask")
                } footer: {
                    if form.provider == nil {
                        FooterText("Local uses Write for me's model: the writing model when it has its own, else "
                                   + "the Language Model. It needs to be an instruct (chat) model.")
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if let problem = form.problem, form.nameProblem == nil {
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
