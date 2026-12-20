import HunchCore
import HunchEndpoint
import SwiftUI

/// Settings → Macros → Online macros, opened: one row per online macro (GIF search, synonyms and
/// antonyms, map links, and currency in unit conversion), each lookup with its own switch; for GIF
/// search also the user's own KLIPY key (kept in the Keychain, never read back into the field).
struct OnlineMacroRows: View {
    let settings: SettingsModel
    @State private var editingKey = false

    /// The category's ⓘ.
    static func categoryInfo(trigger: String) -> String {
        "Macros that look something up online, typed by name: \(trigger)\(MacroSettings.gifKeyword) happy dance "
            + "searches GIFs, \(trigger)\(MacroSettings.synonymKeyword) happy lists synonyms, "
            + "\(trigger)\(MacroSettings.mapKeyword) taipei 101 puts in a map link. Each lookup sends only what you "
            + "type after its name (and your IP address) to its service, and asks before its first use. Map links "
            + "are made on this Mac."
    }

    static func synonymsInfo(trigger: String) -> String {
        "Type \(trigger)\(MacroSettings.synonymKeyword) or \(trigger)\(MacroSettings.antonymKeyword) and a word, "
            + "e.g. \(trigger)\(MacroSettings.synonymKeyword) happy: words from Datamuse show under the cursor. The "
            + "arrow keys pick one and Tab, Return or a click puts it in place of what you typed. This goes online: "
            + "the word, and your IP address, go to Datamuse. Nothing is sent until you allow it at your first "
            + "lookup; off, these macros are skipped."
    }

    static func mapInfo(trigger: String) -> String {
        "Type \(trigger)\(MacroSettings.mapKeyword) and a place or address, e.g. \(trigger)\(MacroSettings.mapKeyword) "
            + "taipei 101: Tab puts in the place and a link that opens it in the map app you choose. Made on this "
            + "Mac; the place isn't looked up or checked."
    }

    static func currencyInfo(trigger: String) -> String {
        "Unit conversion also converts money: \(trigger)100 usd to twd puts in NT$3,215. Codes, symbols and "
            + "common names work (usd, $, dollars, 美金, 台幣). Exchange rates come from Frankfurter once a day "
            + "(nothing you type is sent; your IP address is) and the last ones are kept for when you're offline. "
            + "Asks before the first fetch; off, currencies aren't converted. Uses the trigger of Unit conversion."
    }

    /// A lookup's switch: on unless the user turned it off. Never decided (nil) shows on with a note that
    /// the first use asks (nothing is sent before that answer); turned back on, the first use asks again.
    private func lookupBinding(_ path: WritableKeyPath<MacroSettings, Bool?>) -> Binding<Bool> {
        Binding(get: { settings.settings.macros[keyPath: path] != false }, set: { on in
            var next = settings.settings.macros
            next[keyPath: path] = on ? (next[keyPath: path] == true ? true : nil) : false
            settings.set(\.macros, to: next)
        })
    }

    /// Shown beside a lookup's switch while the user hasn't decided yet.
    @ViewBuilder
    private func asksNote(_ path: KeyPath<MacroSettings, Bool?>) -> some View {
        if settings.settings.macros[keyPath: path] == nil {
            Text("Asks the first time you use it").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The `/gif` row's ⓘ.
    static func gifInfo(trigger: String) -> String {
        "Type \(trigger)\(MacroSettings.gifKeyword) and a search, e.g. \(trigger)\(MacroSettings.gifKeyword) "
            + "happy dance: GIFs from KLIPY show under the cursor. The arrow keys pick one and Tab puts it in: "
            + "as an image in apps that take one (Messages, Mail, Slack, Discord and other chat apps), as a link "
            + "elsewhere. This goes online: what you type after \(MacroSettings.gifKeyword), and your IP address, "
            + "go to KLIPY. Nothing is sent until you allow it at your first search."
    }

    var body: some View {
        let macros = settings.settings.macros
        let trigger = macros.trigger(for: .online)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(trigger + MacroSettings.gifKeyword).font(.body.monospaced())
                SettingLabel("GIF search", info: Self.gifInfo(trigger: trigger))
                    .foregroundStyle(.secondary)
                Spacer()
                asksNote(\.gifsAllowed)
                Toggle("", isOn: lookupBinding(\.gifsAllowed)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            // GIF search's own key, on a row of its own like Ask a model's "Add Model…".
            HStack {
                Spacer()
                Button("Edit Key\u{2026}") { editingKey = true }
            }
            .disabled(macros.gifsAllowed == false)
            HStack {
                Text(trigger + MacroSettings.synonymKeyword + ", " + trigger + MacroSettings.antonymKeyword)
                    .font(.body.monospaced())
                SettingLabel("Synonyms and antonyms", info: Self.synonymsInfo(trigger: trigger))
                    .foregroundStyle(.secondary)
                Spacer()
                asksNote(\.synonymsAllowed)
                Toggle("", isOn: lookupBinding(\.synonymsAllowed)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            HStack {
                Text(trigger + MacroSettings.mapKeyword).font(.body.monospaced())
                SettingLabel("Map link", info: Self.mapInfo(trigger: trigger))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: settings.bind(\.macros.mapProvider)) {
                    ForEach(MapProvider.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            HStack {
                Text(macros.trigger(for: .units) + "100 usd to twd").font(.body.monospaced())
                SettingLabel("Currency", info: Self.currencyInfo(trigger: macros.trigger(for: .units)))
                    .foregroundStyle(.secondary)
                Spacer()
                asksNote(\.currencyAllowed)
                Toggle("", isOn: lookupBinding(\.currencyAllowed)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            .disabled(!macros.isOn(.units))
        }
        .padding(.top, MacrosPane.firstRowGap)
        .sheet(isPresented: $editingKey) { KLIPYKeySheet(done: { editingKey = false }) }
    }
}

/// The user's own KLIPY key for GIF search, kept in the Keychain and never read back into the field.
private struct KLIPYKeySheet: View {
    var done: () -> Void
    @State private var draft = ""
    @State private var hasOwnKey = KeychainKeyStore().hasKey(forAccount: GIFSearchController.keychainAccount)
    @State private var note: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    SecureField("KLIPY key", text: $draft,
                                prompt: Text(hasOwnKey ? "Stored. Paste a new key to replace it" : "Paste your key"))
                        .onSubmit(save)
                    if let note { Text(note).font(.caption).foregroundStyle(.red) }
                } header: {
                    Text("Your KLIPY key")
                } footer: {
                    FooterText(GIFSearchController.hasBundledKey
                        ? "Optional. Hunch comes with a key; your own, from KLIPY's partner panel "
                            + "(partner.klipy.com), is used instead when you add one."
                        : "Needed for GIF search in this copy of Hunch. Get one from KLIPY's partner panel "
                            + "(partner.klipy.com).")
                }
            }
            .formStyle(.grouped)
            HStack {
                if hasOwnKey {
                    Button("Delete Key", role: .destructive) {
                        if KeychainKeyStore().deleteAPIKey(forAccount: GIFSearchController.keychainAccount) {
                            done()
                        } else {
                            note = "The Keychain refused to delete the key."
                        }
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { done() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
        }
        .frame(width: 440, height: 205)
    }

    private func save() {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if KeychainKeyStore().setAPIKey(key, forAccount: GIFSearchController.keychainAccount) {
            done()
        } else {
            note = "The Keychain refused to store the key."
        }
    }
}
