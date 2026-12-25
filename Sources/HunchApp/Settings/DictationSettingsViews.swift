import AppKit
import HunchCore
import HunchOverlay
import Observation
import SwiftUI

// Dictation is part of Hunch like autocomplete: its settings sit in General, Shortcuts,
// Personalization and Model rather than a pane of their own.

/// What dictation's settings show that isn't a setting.
@MainActor
@Observable
final class DictationPaneState {
    static let shared = DictationPaneState()
    /// The system refused the shortcut (another app holds those keys).
    var shortcutRefused = false
    /// EXPERIMENTAL: why the voice instruction shortcut isn't registered, if it isn't.
    var voiceShortcutProblem: String?
    /// EXPERIMENTAL: the system refused the voice conversation shortcut.
    var conversationShortcutRefused = false
    /// Fixes learned from the user correcting dictated text, as the store has them.
    private(set) var fixes: [DictationFix] = []
    private(set) var store: DictationFixStore?

    func attach(_ store: DictationFixStore) {
        self.store = store
        fixes = store.fixes
        store.onChange = { [weak self, weak store] in self?.fixes = store?.fixes ?? [] }
    }
}

/// Settings → Dictation: dictation on or off, and (only while on) its cleanup.
struct DictationGeneralRows: View {
    let model: SettingsModel

    var body: some View {
        Toggle(isOn: model.bind(\.dictation.enabled)) {
            SettingLabel("Dictation", info: "Press the dictation shortcut (\(SettingsLinks.md("Shortcuts", "shortcuts.dictation"))) and speak; the text goes in where you\u{2019}re typing. "
                 + "Tap to start and again to stop, or hold while you speak. Esc cancels.")
        }
        .searchAnchor("dictation.enabled")
        if model.settings.dictation.enabled {
            Toggle(isOn: model.bind(\.dictation.cleanupEnabled)) {
                SettingLabel("AI cleanup", info: "Removes filler and false starts, applies corrections like \u{201C}no wait\u{201D}, adds punctuation, "
                     + "and fits the text to the app: email, chat or an AI prompt.")
            }
            .searchAnchor("dictation.cleanupOn")
            StopSlider(title: "Cleanup", detail: presetHelp, count: DictationPreset.allCases.count,
                       index: Binding(
                           get: { DictationPreset.allCases.firstIndex(of: model.settings.dictation.preset) ?? 1 },
                           set: { model.set(\.dictation.preset, to: DictationPreset.allCases[$0]) }),
                       value: presetName)
            .searchAnchor("dictation.cleanupLevel")
            .dependentRow(enabled: model.settings.dictation.cleanupEnabled)
            Toggle(isOn: model.bind(\.dictation.boostAfterDictation)) {
                SettingLabel("Offer Polish", info: "For a few seconds after the text goes in, the pill shows a blue ghost with sparkles. Click it, or press "
                     + "the \(SettingsLinks.md("Write for me shortcut", "shortcuts.writeForMe")), to polish the paragraphs you dictated into.")
            }
            .searchAnchor("dictation.offerPolish")
            Toggle(isOn: model.bind(\.dictation.liveWords)) {
                SettingLabel("Show words as you speak", info: "Each time you pause, what you just said shows at the text box, so you can "
                     + "check it as you talk. When you stop, the cleaned-up text goes in.")
            }
            .searchAnchor("dictation.liveWords")
            Toggle(isOn: model.bind(\.dictation.instantWords)) {
                SettingLabel("Fill in rough words right away", info: "While you speak, macOS's on-device speech recognition shows "
                     + "rough words at once, and Hunch's own transcription replaces them at each pause. Faster, but the words "
                     + "change as you go. macOS asks once for Speech Recognition access. Nothing leaves this Mac.")
            }
            .searchAnchor("dictation.instantWords")
            .dependentRow(enabled: model.settings.dictation.liveWords)
            .onChange(of: model.settings.dictation.instantWords) { _, on in
                if on, RoughRecognizer.authorization == .notDetermined {
                    Task { _ = await RoughRecognizer.requestAuthorization() }
                }
            }
        }
    }

    private var presetName: String {
        switch model.settings.dictation.preset {
        case .light: "Light"
        case .standard: "Standard"
        case .thorough: "Thorough"
        case .polished: "Polished"
        }
    }

    private var presetHelp: String {
        switch model.settings.dictation.preset {
        case .light: "Adds punctuation and capitals and removes filler words. Your wording stays as you said it."
        case .standard: "Adds punctuation, removes filler, and fixes grammar and run-on sentences."
        case .thorough: "Same cleanup as Standard. When you stop, the last part is heard and cleaned again with the rest, "
            + "so a late \u{201C}scratch that\u{201D} can still change it. Takes a moment longer to finish."
        case .polished: "Fixes punctuation, filler and grammar, and smooths clumsy phrasing while keeping your meaning and voice."
        }
    }
}

/// Shortcuts: the dictation shortcut, with a warning when the system refused it.
struct DictationShortcutRow: View {
    let model: SettingsModel
    private let state = DictationPaneState.shared

    var body: some View {
        LabeledContent("Dictation") {
            KeyRecorder(chord: model.bind(\.dictation.shortcut)).frame(width: 150, height: 24)
        }
        ShortcutConflictWarning(settings: model.settings, keyPath: \.dictation.shortcut)
        if state.shortcutRefused {
            Label("macOS or another app already uses the dictation shortcut. Pick another one.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
        }
    }
}

/// EXPERIMENTAL: the voice instruction shortcut, shown while the feature is on.
struct VoiceInstructionShortcutRow: View {
    let model: SettingsModel
    private let state = DictationPaneState.shared

    var body: some View {
        if model.settings.experimentalVoiceInstructions {
            LabeledContent("Voice instruction (experimental)") {
                KeyRecorder(chord: model.bind(\.voiceInstruction.shortcut)).frame(width: 150, height: 24)
            }
            ShortcutConflictWarning(settings: model.settings, keyPath: \.voiceInstruction.shortcut)
            if let problem = state.voiceShortcutProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

/// Personalization: learning from dictation fixes.
struct DictationLearningSection: View {
    let model: SettingsModel

    var body: some View {
        Section {
            Toggle(isOn: model.bind(\.dictation.learnFromFixes)) {
                SettingLabel("Learn from fixes", info: "When you correct a word Hunch dictated, it fixes that mishearing in later dictations, and with \(SettingsLinks.md("Learn words and phrases", "personalization.learnWords")) on, adds the word to your learned words. Never in code editors or apps where learning is off.")
            }
            .searchAnchor("personalization.learnFromFixes")
        } header: {
            Text("Dictation learning")
        } footer: {
            FooterText("Tips: The dictation log is in "
                       + SettingsLinks.md("Privacy & Data \u{2192} Diagnostics", "privacy.debugLogging") + ".")
        }
    }
}

/// The learned-words sheet: fixes learned from dictation. Heard → written (editable), on/off, how
/// often, when, delete.
struct DictationFixesEditor: View {
    private let state = DictationPaneState.shared
    @State private var confirmDeleteAll = false

    private var shown: [DictationFix] { state.fixes.sorted { $0.lastFixed > $1.lastFixed } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Table(shown) {
                TableColumn("On") { fix in
                    Toggle("", isOn: Binding(get: { fix.enabled }, set: { on in
                        var changed = fix
                        changed.enabled = on
                        state.store?.update(changed)
                    }))
                    .labelsHidden().toggleStyle(.checkbox)
                }.width(30)
                TableColumn("Heard") { fix in Text(fix.heard).foregroundStyle(.secondary) }
                TableColumn("Written") { fix in WrittenCell(fix: fix, store: state.store) }
                TableColumn("Fixed") { fix in Text(fix.count == 1 ? "once" : "\(fix.count)×") }.width(50)
                TableColumn("Last fixed") { fix in
                    Text(fix.lastFixed, format: .relative(presentation: .named))
                }.width(110)
                TableColumn("") { fix in
                    Button(role: .destructive) { state.store?.remove(id: fix.id) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                }.width(30)
            }
            .frame(height: 200)
            HStack {
                Button("Delete All\u{2026}", role: .destructive) { confirmDeleteAll = true }
                    .disabled(state.fixes.isEmpty)
                    .confirmationDialog("Delete all learned dictation fixes?", isPresented: $confirmDeleteAll) {
                        Button("Delete All", role: .destructive) { state.store?.removeAll() }
                    } message: {
                        Text("The words stay in Learned words. This can't be undone.")
                    }
            }
            Text("When you correct a word Hunch dictated, the mishearing is fixed in later dictations. Turn a fix "
                 + "off to keep it without using it; edit what's written by clicking it. The right word is also in "
                 + "Learned words.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// An editable "written" cell; saves on Return.
private struct WrittenCell: View {
    let fix: DictationFix
    let store: DictationFixStore?
    @State private var written = ""

    var body: some View {
        TextField("Written", text: $written)
            .textFieldStyle(.plain)
            .onSubmit(save)
            .onAppear { written = fix.written }
            .onChange(of: fix.written) { _, new in written = new }
    }

    private func save() {
        let text = written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != fix.written else { written = fix.written; return }
        var changed = fix
        changed.written = text
        store?.update(changed)
    }
}

/// EXPERIMENTAL: the voice conversation shortcut, shown while the feature is on.
struct ConversationShortcutRow: View {
    let model: SettingsModel
    private let state = DictationPaneState.shared

    var body: some View {
        if model.settings.conversation.enabled {
            LabeledContent("Voice conversation (experimental)") {
                KeyRecorder(chord: model.bind(\.conversation.shortcut)).frame(width: 150, height: 24)
            }
            ShortcutConflictWarning(settings: model.settings, keyPath: \.conversation.shortcut)
            if state.conversationShortcutRefused {
                Label("macOS or another app already uses these keys. Pick another shortcut.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

/// Settings → Dictation → Voice conversation (EXPERIMENTAL): on or off, and (only while on) the
/// voice, its speed, how long a pause ends your turn, and Confirm before send.
struct ConversationRows: View {
    let model: SettingsModel
    @State private var voices: [SpeechOutput.Voice] = SpeechOutput.voices()

    var body: some View {
        Toggle(isOn: model.bind(\.conversation.enabled)) {
            SettingLabel("Voice conversation", info: "Press the voice conversation shortcut (\(SettingsLinks.md("Shortcuts", "shortcuts.conversation"))) in a chat. "
                 + "Hunch reads each new reply aloud, then listens: what you say goes in the text box and is sent. "
                 + "Say \u{201C}stop\u{201D} or press the shortcut again to end it; while a reply is being read, the shortcut skips to your turn. "
                 + "Works in chats that label their messages for screen readers, such as Claude. Uses dictation\u{2019}s speech model and cleanup.")
        }
        .searchAnchor("dictation.conversation")
        .disabled(!model.settings.dictation.enabled)
        if model.settings.conversation.enabled {
            Toggle(isOn: model.bind(\.conversation.confirmBeforeSend)) {
                SettingLabel("Confirm before send", info: "On: Hunch reads your message back and waits for \u{201C}send it\u{201D}, \u{201C}change it to \u{2026}\u{201D} or \u{201C}cancel\u{201D}. "
                     + "Off: it sends after a short pause unless you say \u{201C}wait\u{201D}.")
            }
            .searchAnchor("dictation.conversationConfirm")
            Toggle(isOn: model.bind(\.conversation.endTurnWithShortcut)) {
                SettingLabel("End my answer with the dictation shortcut", info: "On: the mic stays open, however long you pause, until you press the "
                     + "\(SettingsLinks.md("dictation shortcut", "shortcuts.dictation")). Off: your answer ends after the pause set below. "
                     + "Short commands like \u{201C}send it\u{201D} always end on a pause.")
            }
            .searchAnchor("dictation.conversationEndWithShortcut")
            LabeledContent {
                HStack {
                    Slider(value: Binding(get: { model.settings.conversation.silence },
                                          set: { model.set(\.conversation.silenceSeconds, to: ($0 * 10).rounded() / 10) }),
                           in: ConversationSettings.silenceRange, step: 0.1)
                    Text(String(format: "%.1f s", model.settings.conversation.silence))
                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                .frame(width: 240)
            } label: {
                SettingLabel("End my turn after", info: "How long you can pause before Hunch takes what you said as finished.")
            }
            .searchAnchor("dictation.conversationSilence")
            if !model.settings.conversation.confirmBeforeSend {
                LabeledContent {
                    HStack {
                        Slider(value: Binding(get: { model.settings.conversation.sendDelay },
                                              set: { model.set(\.conversation.sendDelaySeconds, to: ($0 * 10).rounded() / 10) }),
                               in: ConversationSettings.sendDelayRange, step: 0.1)
                        Text(String(format: "%.1f s", model.settings.conversation.sendDelay))
                            .monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    .frame(width: 240)
                } label: {
                    SettingLabel("Send after", info: "How long Hunch waits for \u{201C}wait\u{201D} or \u{201C}cancel\u{201D} before sending your message. "
                         + "0 sends right away. The dictation shortcut sends it sooner.")
                }
                .searchAnchor("dictation.conversationSendDelay")
            }
            Toggle(isOn: model.bind(\.conversation.summarize)) {
                SettingLabel("Summarize long replies", info: "A reply that would take a while to read is summarized by the "
                     + "on-device model first, and you hear \u{201C}In short: \u{2026}\u{201D}. Say \u{201C}read it all\u{201D} "
                     + "to hear the whole reply. If the summary takes too long, the whole reply is read.")
            }
            .searchAnchor("dictation.conversationSummarize")
            if model.settings.conversation.summarize {
                LabeledContent {
                    HStack {
                        Slider(value: Binding(get: { model.settings.conversation.summarizeAfter },
                                              set: { model.set(\.conversation.summarizeAfterSeconds, to: ($0 / 5).rounded() * 5) }),
                               in: ConversationSettings.summarizeRange, step: 5)
                        Text("\(Int(model.settings.conversation.summarizeAfter)) s")
                            .monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    .frame(width: 240)
                } label: {
                    SettingLabel("Summarize replies longer than", info: "How long a reply would take to read aloud at the speed set below.")
                }
                .searchAnchor("dictation.conversationSummarizeAfter")
                .dependentRow()
            }
            Picker(selection: Binding(get: { model.settings.conversation.voiceIdentifier ?? "" },
                                      set: { model.set(\.conversation.voiceIdentifier, to: $0.isEmpty ? nil : $0) })) {
                Text("System voice").tag("")
                ForEach(voices) { Text($0.label).tag($0.id) }
            } label: {
                SettingLabel("Voice", info: "System voice is the one picked in System Settings \u{2192} Accessibility \u{2192} Spoken Content, Siri voices included. "
                     + "The others are the voices installed on this Mac. Premium and Enhanced ones sound much better than the basic ones; they\u{2019}re free downloads under System Voice \u{2192} Manage Voices.")
            }
            .searchAnchor("dictation.conversationVoice")
            LabeledContent {
                HStack(spacing: 10) {
                    ForEach(ConversationGlow.State.key, id: \.name) { entry in
                        HStack(spacing: 4) {
                            Capsule().fill(Color(nsColor: entry.state.color)).frame(width: 14, height: 4)
                            Text(entry.name).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } label: {
                SettingLabel("Colors", info: "While the mode is on, a line glows along the bottom of the chat\u{2019}s text box. "
                     + "Its color says what Hunch is doing; on your turn it brightens with your voice.")
            }
            .searchAnchor("dictation.conversationColors")
            LabeledContent {
                Slider(value: Binding(get: { model.settings.conversation.rate },
                                      set: { model.set(\.conversation.speechRate, to: $0) }),
                       in: ConversationSettings.rateRange)
                    .frame(width: 240)
            } label: {
                SettingLabel("Speed", info: "How fast replies are read.")
            }
            .searchAnchor("dictation.conversationSpeed")
            HStack {
                Button("Get More Voices\u{2026}") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpeakableItems")!)
                }
                Button("Refresh List") { voices = SpeechOutput.voices() }
                Spacer()
            }
        }
    }
}
