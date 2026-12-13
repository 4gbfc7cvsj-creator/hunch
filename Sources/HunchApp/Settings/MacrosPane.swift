import Foundation
import HunchCore
import HunchMacros
import SwiftUI

/// Settings → Macros: a trigger and a short query in any text box; Tab takes the result. Math, unit
/// conversion and dates work them out on this Mac; snippets are the user's text; model commands and
/// Ask a Model send text to a model. Three sections: the switch, Category (each kind's trigger and
/// on/off, with the snippet, command and Ask lists folded into their rows) and Examples.
struct MacrosPane: View {
    let model: SettingsModel
    @State private var editingSnippet: SnippetForm?
    @State private var editingCommand: CommandForm?
    /// The kinds whose rows are open, kept between visits ("snippets,commands").
    @AppStorage("macrosOpenKinds") private var openRaw = ""
    /// Bumped when a typed trigger is refused, so the field shows the stored trigger again.
    @State private var triggerRefresh = 0

    private var macros: MacroSettings { model.settings.macros }

    static let dateCodesInfo = "Dates and times take format codes after them: yyyy or yy year, m or mm "
        + "month number, mmm Dec, mmmm December, d or dd day, ddd Fri, dddd Friday, h or hh hour, "
        + "mm minutes, ss seconds. mm is minutes right after an hour code or before ss, the month "
        + "anywhere else. Written together (mmdd) they follow your region's order; with "
        + "punctuation (dd.mm.yyyy, h:mm) they're used as written. Add 24h for a 24-hour clock."

    var body: some View {
        Form {
            Section {
                Toggle(isOn: model.bind(\.macros.enabled)) {
                    SettingLabel("Macros", info: "Type a trigger and a macro in any text box, e.g. /5*12, /tmrw or "
                                 + "/10km to mi. When it has a result, the result shows after the cursor; Tab puts "
                                 + "it in place of what you typed. Anything else you type after a trigger is left "
                                 + "alone, so apps' own slash commands still work.")
                }
                .searchAnchor("macros.enabled")
            } footer: {
                FooterText("Tips: Apps and sites can turn macros or single kinds off, or use their own triggers, in "
                           + SettingsLinks.md("Apps & Sites", "apps.macros") + ". Escape hides a macro's result.")
            }

            if macros.enabled {
                categorySection
                examplesSection
            }
        }
        .formStyle(.grouped)
        .searchScrollTarget("macros", fallback: "macros.enabled") { anchor in
            // A search result inside a closed row opens it first.
            switch anchor {
            case "macros.snippets": setOpen(.snippets, true)
            case "macros.commands": setOpen(.commands, true)
            case "macros.ask": setOpen(.ask, true)
            case "macros.online": setOpen(.online, true)
            default: break
            }
        }
        .sheet(item: $editingSnippet) { form in SnippetSheet(form: form, done: { editingSnippet = nil }) }
        .sheet(item: $editingCommand) { form in CommandSheet(form: form, done: { editingCommand = nil }) }
    }

    // MARK: Category

    private var categorySection: some View {
        Section {
            ForEach(MacroKind.allCases) { kind in
                switch kind {
                case .math, .units, .dates:
                    LabeledContent { controls(kind) } label: { kindLabel(kind) }
                case .snippets: listRow(.snippets).searchAnchor("macros.snippets")
                case .commands: listRow(.commands).searchAnchor("macros.commands")
                case .ask: listRow(.ask).searchAnchor("macros.ask")
                case .online: listRow(.online).searchAnchor("macros.online")
                }
            }
        } header: {
            SettingLabel("Category", info: "Each kind of macro: its trigger, the character typed before it, and "
                         + "whether it's on. One symbol each; kinds can share one.")
                .searchAnchor("macros.category")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let note = MacroNames.clashNote(MacroNames.clashes(in: macros, asks: model.settings.directPrompts)) {
                    FooterText(note)
                }
                FooterText("Tips: Give a kind its own trigger to keep it apart, e.g. = for math (=5+5) or > for "
                           + "conversions (>10km to mi).")
                if isOpen(.snippets) {
                    FooterText("Tips: With snippets, type the first letters of a name to see the rest; Tab takes it.")
                }
                if isOpen(.commands) {
                    FooterText("Tips: Each model command chooses what it reads (the paragraph or everything above "
                               + "it), whether the result replaces that text or goes in after it, and which model "
                               + "it uses.")
                }
                if isOpen(.ask) {
                    FooterText("Tips: For Ask a model, type the trigger and the name alone, then Tab, to write the prompt in "
                               + "the panel. Escape hides the Ask hint for that prompt.")
                }
            }
        }
    }

    /// A kind with a list (snippets, commands, Ask models): its controls, and the list when open.
    /// Its own chevron rather than a DisclosureGroup, whose label row is inset on the right, so the
    /// switches line up with the plain kinds' ones.
    private func listRow(_ kind: MacroKind) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LabeledContent {
                controls(kind)
            } label: {
                HStack(spacing: 6) {
                    Button { withAnimation(.easeInOut(duration: 0.15)) { setOpen(kind, !isOpen(kind)) } } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isOpen(kind) ? 90 : 0))
                            .frame(width: 12, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isOpen(kind) ? "Collapse" : "Expand")
                    kindLabel(kind)
                }
            }
            if isOpen(kind) {
                Group {
                    switch kind {
                    case .snippets: snippetRows
                    case .commands: commandRows
                    case .online: OnlineMacroRows(settings: model)
                    default: DirectPromptsRows(settings: model)
                    }
                }
                .disabled(!macros.isOn(kind))
            }
        }
    }

    @ViewBuilder private func kindLabel(_ kind: MacroKind) -> some View {
        switch kind {
        case .dates: SettingLabel(kind.title, info: Self.dateCodesInfo).searchAnchor("macros.dates")
        case .snippets:
            SettingLabel(kind.title, info: "Text you use often, typed by name: \(macros.trigger(for: .snippets))sig "
                         + "puts in your signature. Snippets can hold {date}, {time}, {clipboard} and {cursor} "
                         + "(where the cursor ends up); {date mmdd} or {time h:mm} take the date format codes.")
        case .commands:
            SettingLabel(kind.title, info: "Saved instructions for a model, typed by name after some text: "
                         + "\(macros.trigger(for: .commands))fix corrects the paragraph before it. Tab puts the "
                         + "result in, or first shows it in a panel for commands set to Show the result first.")
        case .ask: SettingLabel(kind.title, info: DirectPromptsRows.info(trigger: macros.trigger(for: .ask)))
        case .online: SettingLabel(kind.title, info: OnlineMacroRows.categoryInfo(trigger: macros.trigger(for: .online)))
        default: Text(kind.title)
        }
    }

    /// The kind's trigger field and on/off switch.
    private func controls(_ kind: MacroKind) -> some View {
        HStack(spacing: 10) {
            TextField("", text: triggerBinding(kind), prompt: Text(MacroSettings.defaultTrigger))
                .labelsHidden()
                .font(.body.monospaced())
                .multilineTextAlignment(.center)
                .frame(width: 44)
                .help("The trigger typed before this kind")
            Toggle("", isOn: Binding(get: { macros.isOn(kind) }, set: { on in
                var next = macros
                next.setOn(on, for: kind)
                model.set(\.macros, to: next)
            }))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
    }

    /// Clearing the field puts back the default trigger: the switch is what turns a kind off.
    private func triggerBinding(_ kind: MacroKind) -> Binding<String> {
        Binding(get: { _ = triggerRefresh; return macros.triggers[kind.rawValue] ?? "" }, set: { typed in
            let trimmed = typed.trimmingCharacters(in: .whitespaces)
            let value = String(trimmed.suffix(1))
            guard value.isEmpty || MacroSettings.isUsableTrigger(value) else {
                triggerRefresh += 1  // the field goes back to the stored trigger
                return
            }
            var next = macros
            next.triggers[kind.rawValue] = value.isEmpty || value == MacroSettings.defaultTrigger ? nil : value
            model.set(\.macros, to: next)
        })
    }

    private func isOpen(_ kind: MacroKind) -> Bool {
        openRaw.split(separator: ",").contains { $0 == kind.rawValue }
    }

    private func setOpen(_ kind: MacroKind, _ open: Bool) {
        var kinds = Set(openRaw.split(separator: ",").map(String.init))
        if open { kinds.insert(kind.rawValue) } else { kinds.remove(kind.rawValue) }
        openRaw = kinds.sorted().joined(separator: ",")
    }

    // MARK: Snippets

    /// Room between a list row's header (its trigger and switch) and the first item under it.
    static let firstRowGap: CGFloat = 8

    @ViewBuilder private var snippetRows: some View {
        ForEach(macros.snippets) { snippet in
            HStack {
                Text(macros.trigger(for: .snippets) + snippet.name).font(.body.monospaced())
                Text(snippet.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Edit…") { editingSnippet = SnippetForm(settings: model, editing: snippet) }
                Button(role: .destructive) {
                    var next = macros
                    next.snippets.removeAll { $0.id == snippet.id }
                    model.set(\.macros, to: next)
                } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove")
            }
            .padding(.top, snippet.id == macros.snippets.first?.id ? Self.firstRowGap : 0)
        }
        HStack {
            Spacer()
            Button("Add Snippet…") { editingSnippet = SnippetForm(settings: model, editing: nil) }
        }
        .padding(.top, macros.snippets.isEmpty ? Self.firstRowGap : 0)
    }

    // MARK: Model commands

    @ViewBuilder private var commandRows: some View {
        ForEach(macros.commands) { command in
            HStack {
                Text(macros.trigger(for: .commands) + command.name).font(.body.monospaced())
                Text(command.label).foregroundStyle(.secondary)
                if command.isOnline { OnlineBadge() }
                Spacer()
                Button("Edit…") { editingCommand = CommandForm(settings: model, editing: command) }
                Button(role: .destructive) {
                    var next = macros
                    next.commands.removeAll { $0.id == command.id }
                    model.set(\.macros, to: next)
                } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove")
            }
            .padding(.top, command.id == macros.commands.first?.id ? Self.firstRowGap : 0)
        }
        HStack {
            Spacer()
            Button("Add Command…") { editingCommand = CommandForm(settings: model, editing: nil) }
            if !MacroNames.restorableBuiltIns(existing: macros.commands, builtIns: ModelMacro.builtIns).isEmpty {
                Button("Restore Built-in Commands") {
                    var next = macros
                    next.commands += MacroNames.restorableBuiltIns(existing: next.commands, builtIns: ModelMacro.builtIns)
                    model.set(\.macros, to: next)
                }
            }
        }
        .padding(.top, macros.commands.isEmpty ? Self.firstRowGap : 0)
    }

    // MARK: Examples

    private var examplesSection: some View {
        Section {
            ForEach(Self.examples(macros), id: \.typed) { example in
                HStack {
                    Text(example.typed).font(.body.monospaced())
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(example.result).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                }
            }
        } header: {
            SettingLabel("Examples", info: "What you'd type with your triggers, and what Tab puts in. Only kinds "
                         + "that are on are shown.")
                .searchAnchor("macros.examples")
        }
    }

    /// Each example is worked out by the real detector, so the list shows only what works now.
    static func examples(_ settings: MacroSettings) -> [(typed: String, result: String)] {
        let queries: [(MacroKind, String)] = [
            (.math, "12*7"), (.math, "15% of 80"), (.math, "(3+4)^2"),
            (.units, "10km to mi"), (.units, "72f to c"), (.units, "2 cups in ml"),
            (.dates, "today"), (.dates, "tmrw"), (.dates, "next fri"), (.dates, "+2w"), (.dates, "now"),
            (.dates, "today iso"), (.dates, "today mmdd"), (.dates, "next fri mmmd h:mm"),
            (.online, "map taipei 101"),
        ]
        var out: [(String, String)] = []
        for (kind, query) in queries {
            let typed = settings.trigger(for: kind) + query
            guard settings.isOn(kind),
                  let match = MacroDetector.detect(before: typed, settings: settings.effective(), models: []),
                  match.kind == kind, case .insert(let text, _) = match.action else { continue }
            out.append((typed, text))
        }
        return out
    }
}

// MARK: Snippet editor

@MainActor
@Observable
final class SnippetForm: Identifiable {
    let id: UUID
    let isNew: Bool
    var name: String
    var text: String
    @ObservationIgnored private let settings: SettingsModel

    init(settings: SettingsModel, editing existing: MacroSnippet?) {
        self.settings = settings
        id = existing?.id ?? UUID()
        isNew = existing == nil
        name = existing?.name ?? ""
        text = existing?.text ?? ""
    }

    /// A new snippet holding `text` (a learned reply), with a name made from it that no other macro on
    /// the snippet trigger uses.
    init(settings: SettingsModel, newWithText text: String) {
        self.settings = settings
        id = UUID()
        isNew = true
        self.text = text
        let macros = settings.settings.macros
        let taken = MacroNames.names(on: macros.trigger(for: .snippets), in: macros, asks: settings.settings.directPrompts)
        name = MacroNames.suggestedName(for: text, taken: taken)
    }

    private var taken: [String] {
        let macros = settings.settings.macros
        return MacroNames.names(on: macros.trigger(for: .snippets), in: macros,
                                asks: settings.settings.directPrompts, exceptID: id)
    }

    var nameProblem: String? { MacroNames.problem(name.trimmingCharacters(in: .whitespaces), taken: taken) }
    /// A model command with the same name: the snippet wins (said, not refused).
    var shadowsCommand: Bool {
        let macros = settings.settings.macros
        return macros.trigger(for: .commands) == macros.trigger(for: .snippets)
            && macros.commands.contains { $0.name.lowercased() == name.lowercased() }
    }
    var problem: String? { nameProblem ?? (text.isEmpty ? "Add the text to put in." : nil) }

    func save() -> Bool {
        guard problem == nil else { return false }
        var next = settings.settings.macros
        let snippet = MacroSnippet(id: id, name: name.trimmingCharacters(in: .whitespaces), text: text)
        if let index = next.snippets.firstIndex(where: { $0.id == id }) { next.snippets[index] = snippet }
        else { next.snippets.append(snippet) }
        settings.set(\.macros, to: next)
        return true
    }
}

struct SnippetSheet: View {
    @Bindable var form: SnippetForm
    var done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $form.name, prompt: Text("e.g. sig")).font(.body.monospaced())
                    if !form.name.isEmpty, let problem = form.nameProblem {
                        Text(problem).font(.caption).foregroundStyle(.red)
                    } else if form.shadowsCommand {
                        Text("A model command has this name too; the snippet will be used.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextEditor(text: $form.text)
                        .font(.body)
                        .frame(minHeight: 120)
                } header: {
                    Text(form.isNew ? "New snippet" : "Snippet")
                } footer: {
                    FooterText("Tips: {date} and {time} put in the current date or time ({date mmdd} for 12/04), "
                               + "{clipboard} what you last copied, and {cursor} marks where the cursor ends up.")
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { done() }.keyboardShortcut(.cancelAction)
                Button("Save") { if form.save() { done() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(form.problem != nil)
            }
            .padding()
        }
        .frame(width: 480, height: 400)
    }
}

// MARK: Command editor

@MainActor
@Observable
final class CommandForm: Identifiable {
    let id: UUID
    let isNew: Bool
    var name: String
    var label: String
    var instruction: String
    var input: ModelMacro.Input
    var output: ModelMacro.Output
    var review: Bool
    var readsScreen: Bool
    /// nil = the local model.
    var providerID: UUID?
    var modelName: String
    let models = ModelListLoader()
    @ObservationIgnored private let settings: SettingsModel

    init(settings: SettingsModel, editing existing: ModelMacro?) {
        self.settings = settings
        id = existing?.id ?? UUID()
        isNew = existing == nil
        name = existing?.name ?? ""
        label = existing?.label ?? ""
        instruction = existing?.instruction ?? ""
        input = existing?.input ?? .paragraph
        output = existing?.output ?? .replace
        review = existing?.review ?? true
        readsScreen = existing?.readsScreen ?? false
        switch existing?.source {
        case .endpoint(let config)?:
            providerID = ProviderAccount.owning(config, in: settings.settings.providers)?.id
            modelName = config.model
        case .local?, nil:
            providerID = nil
            modelName = ""
        }
    }

    var providers: [ProviderAccount] { settings.settings.providers }
    /// The screen switch is offered only while screen awareness is on (a saved choice is kept).
    var screenAwarenessOn: Bool { settings.settings.screenContextEnabled }
    var provider: ProviderAccount? { providers.first { $0.id == providerID } }

    private var taken: [String] {
        let macros = settings.settings.macros
        return MacroNames.names(on: macros.trigger(for: .commands), in: macros,
                                asks: settings.settings.directPrompts, exceptID: id)
    }

    var nameProblem: String? { MacroNames.problem(name.trimmingCharacters(in: .whitespaces), taken: taken) }

    var problem: String? {
        if let nameProblem { return nameProblem }
        if label.trimmingCharacters(in: .whitespaces).isEmpty { return "Give it a label for the hint." }
        if instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write the instruction." }
        if provider != nil, modelName.trimmingCharacters(in: .whitespaces).isEmpty { return "Choose a model." }
        return nil
    }

    func save() -> Bool {
        guard problem == nil else { return false }
        let source: PromptModel.Source = provider
            .map { .endpoint($0.config(model: modelName.trimmingCharacters(in: .whitespacesAndNewlines), timeoutSeconds: 120)) }
            ?? .local
        let command = ModelMacro(id: id, name: name.trimmingCharacters(in: .whitespaces),
                                 label: label.trimmingCharacters(in: .whitespaces),
                                 instruction: instruction.trimmingCharacters(in: .whitespacesAndNewlines),
                                 input: input, output: output, source: source, review: review,
                                 readsScreen: readsScreen)
        var next = settings.settings.macros
        if let index = next.commands.firstIndex(where: { $0.id == id }) { next.commands[index] = command }
        else { next.commands.append(command) }
        settings.set(\.macros, to: next)
        return true
    }
}

struct CommandSheet: View {
    @Bindable var form: CommandForm
    var done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $form.name, prompt: Text("e.g. fix")).font(.body.monospaced())
                    if !form.name.isEmpty, let problem = form.nameProblem {
                        Text(problem).font(.caption).foregroundStyle(.red)
                    }
                    TextField("Label", text: $form.label, prompt: Text("e.g. Fix grammar"))
                    LabeledContent("Instruction") {
                        TextEditor(text: $form.instruction).frame(minHeight: 70)
                    }
                    Picker("Reads", selection: $form.input) {
                        Text("The paragraph before it").tag(ModelMacro.Input.paragraph)
                        Text("All the text above it").tag(ModelMacro.Input.allAbove)
                    }
                    if form.screenAwarenessOn {
                        Toggle(isOn: $form.readsScreen) {
                            SettingLabel("Also read the screen", info: "The model also gets what's on screen around "
                                         + "the field, as background (for example, to answer the chat you're in). "
                                         + "Skipped in apps and sites where screen awareness is off.")
                        }
                    }
                    Picker("Result", selection: $form.output) {
                        Text("Replaces that text").tag(ModelMacro.Output.replace)
                        Text("Goes in after it").tag(ModelMacro.Output.insert)
                    }
                    Toggle(isOn: $form.review) {
                        SettingLabel("Show the result first", info: "On: Tab opens the result in a panel, where you "
                                     + "can ask for changes, then Insert puts it in. Off: Tab puts the result straight "
                                     + "in (Undo in the app takes it back).")
                    }
                    ProviderModelPicker(providers: form.providers, providerID: $form.providerID,
                                        modelName: $form.modelName, includesLocal: true,
                                        localDetail: "Write for me's model", loader: form.models)
                } header: {
                    Text(form.isNew ? "New model command" : "Model command")
                } footer: {
                    if let provider = form.provider, provider.isOnline, form.readsScreen, form.screenAwarenessOn {
                        FooterText("The screen text is sent to \(provider.name) along with "
                                   + "the text.")
                    } else if form.provider == nil {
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
        .frame(width: 540, height: 500)
    }
}
