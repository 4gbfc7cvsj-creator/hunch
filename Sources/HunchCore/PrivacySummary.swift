import Foundation

/// The Privacy pane's "What stays on this Mac" list. Pure, so every switch combination is tested:
/// the pane is a promise and each sentence must hold.
public enum PrivacySummary {
    /// One row of the Privacy pane: a short bold label (nil for a plain line) and a sentence or two.
    public struct Item: Equatable, Sendable {
        public let label: String?
        public let text: String

        public init(_ label: String?, _ text: String) {
            self.label = label
            self.text = text
        }
    }

    /// "What leaves this Mac": nothing by default, then each online (or local) model that text goes to,
    /// and what it is sent. Mirrors `EndpointCompletionEngine.outbound`, which strips the rest for a
    /// remote host. `catalogHost` is where models are downloaded from; `automaticUpdates`, the Updates switch.
    public static func leaves(settings s: HunchSettings, catalogHost: String, automaticUpdates: Bool) -> [Item] {
        var out = [Item(nil, "By default, nothing you type or say leaves this Mac. Suggestions, Write for me and "
                        + "dictation run here, and Hunch collects no analytics.")]
        // Write for me (and dictation cleanup, which uses Write for me's model) follows the Language Model
        // unless a separate writing model is on.
        let suggest = s.engine == .endpoint ? s.endpoint : nil
        let write = s.useWritingModel ? (s.writeEngine == .endpoint ? s.writeEndpoint : nil) : suggest
        var local: [String] = []
        if let c = suggest {
            if EndpointHost.isLoopback(c.baseURL) { local.append(name(c, s)) } else {
                out.append(Item("Suggestions \u{2192} \(name(c, s))",
                                "The text before your cursor and the box\u{2019}s label or placeholder, with secrets "
                                + "removed, plus your instructions, About me and the conversation\u{2019}s tone (casual or "
                                + "formal, read on this Mac). "
                                + "Never the text after the cursor, screen text, clipboard, window title, app or site "
                                + "name, learned words or your saved sentences."))
            }
        }
        if let c = write {
            if EndpointHost.isLoopback(c.baseURL) { local.append(name(c, s)) } else {
                out.append(Item("Write for me and dictation cleanup \u{2192} \(name(c, s))",
                                "Your instruction, the text it works on and the text before it in the box, plus "
                                + "your instructions and About me, with secrets removed. For dictation, only what you "
                                + "said. Never screen text or the text after the cursor."))
            }
        }
        for prompt in s.directPrompts {
            guard case .endpoint(let c) = prompt.source else { continue }
            if EndpointHost.isLoopback(c.baseURL) { local.append(name(c, s)) } else {
                out.append(Item("Ask a model \u{2192} \(prompt.name.isEmpty ? name(c, s) : prompt.name)",
                                "Only a prompt you type after its name, when you press Tab."))
            }
        }
        for command in s.macros.commands {
            guard case .endpoint(let c) = command.source else { continue }
            if EndpointHost.isLoopback(c.baseURL) { local.append(name(c, s)) } else {
                let what = command.input == .paragraph ? "the paragraph before it" : "the text above it in the box"
                // Also read the screen: the window's text from screen awareness goes too (up to
                // `ModelMacro.screenCharacterLimit` characters), when screen awareness has a read there.
                let sent = command.readsScreen
                    ? "Its instruction, \(what) and the text on screen in that window (up to "
                        + "\(ModelMacro.screenCharacterLimit.formatted()) characters, when screen awareness "
                        + "is on there), only when you press Tab on it."
                    : "Its instruction and \(what), only when you press Tab on it."
                out.append(Item("Macro \(s.macros.trigger(for: .commands))\(command.name) \u{2192} \(name(c, s))", sent))
            }
        }
        for server in uniqued(local) {
            out.append(Item("\(server) on this Mac", "Text goes to it like to Hunch\u{2019}s own model, and stays on this Mac."))
        }
        if s.engine == .endpoint || write != nil {
            out.append(Item("Quick replies", "Never use an online model: the screen text they need stays on this Mac."))
        }
        // Any model or server outside Hunch: the Local only switch (job 122) keeps a place's text from it.
        let anyEndpoint = suggest != nil || write != nil
            || s.directPrompts.contains { if case .endpoint = $0.source { true } else { false } }
            || s.macros.commands.contains { if case .endpoint = $0.source { true } else { false } }
        if anyEndpoint {
            out.append(Item("Local only", "Apps and websites set to Local only in Apps & Sites never send text to an "
                            + "online model: suggestions, autocorrect, Write for me, dictation cleanup and quick "
                            + "replies there use only Hunch\u{2019}s own model, and macros only models on this Mac."))
        }
        if !s.providers.isEmpty {
            out.append(Item("API keys", "Kept in your Mac\u{2019}s Keychain and sent only to their own service."))
        }
        out.append(Item("Model downloads", "Hunch connects to \(catalogHost) only when you download or search for a model."))
        out.append(Item("Updates", "Hunch asks GitHub for the latest version "
                        + (automaticUpdates ? "once a day, and " : "")
                        + "when you click Check for Updates. Nothing about you or your text is sent."))
        return out
    }

    /// A model's service as the user knows it: the provider, a custom server's name, else its host.
    static func name(_ c: EndpointConfig, _ s: HunchSettings) -> String {
        if let p = c.provider, p != .custom { return p.displayName }
        if let id = c.providerID, let account = s.providers.first(where: { $0.id == id }),
           !account.customName.isEmpty {
            return account.customName
        }
        return c.baseURL.host(percentEncoded: false) ?? c.baseURL.absoluteString
    }

    private static func uniqued(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    /// Shown under the Debug logging switch while it is on: what the logs keep, and where.
    public static let debugLoggingDisclaimer =
        "Saves in plain text, on this Mac only: each AI chat and email message you type, with the screen text "
        + "near it; messages with a misspelling, a Backspace or an autocorrect fix, as typed and as they ended "
        + "up; what became of each suggestion and automatic fix (its words, not the rest of your text), kept "
        + "90 days; and what you dictated, with the cleaned text. Also logs timings, sizes and details about the "
        + "fields you type in. Files are in ~/Library/Logs/Hunch and ~/Library/Application Support/Hunch. "
        + "While Settings is open, Hunch also shows a Dock icon so testing tools can find it. "
        + "Turning this off stops logging; saved logs stay until you delete them in Saved logs. "
        + "Screen strips saved for caret debugging are deleted when you turn it off."

    /// A link to a pane or row of Settings, in the form the app's `SettingsLinks` opens.
    private static func link(_ text: String, _ target: String) -> String {
        "[\(text)](hunch-settings://go/\(target))"
    }

    /// `logsSaved`: whether any saved log is on disk (they stay after Debug logging is turned off).
    public static func kept(settings: HunchSettings, logsSaved: Bool = false) -> [String] {
        var out: [String] = []
        // Dictation fixes are kept under their own switch, whatever "Learn words and phrases" says.
        let fixes = settings.dictation.enabled && settings.dictation.learnFromFixes
        if settings.learning.enabled {
            out.append("Learned words and phrases"
                       + (settings.learning.styleExamplesEnabled ? ", and a few sentences you wrote," : "")
                       + " are saved encrypted. Review or delete them in "
                       + link("Learned data", "personalization.learnedData") + ".")
        } else if fixes {
            out.append("Learn words and phrases is off, so the words and sentences you type aren\u{2019}t saved, "
                       + "except the dictation fixes below.")
        } else {
            out.append("Learning is off, so nothing you type is saved.")
        }
        if fixes {
            out.append("When you correct a word you dictated, the word heard and the word you wrote are saved as a "
                       + "dictation fix (not encrypted)"
                       + (settings.learning.enabled ? ", and the word is added to your learned words" : "")
                       + ". Turn this off with " + link("Learn from fixes", "personalization.learnFromFixes") + ".")
        }
        // Screen context can be on in Discord by its own setting with Screen Awareness off.
        if settings.learning.enabled {
            out.append("In Discord with screen context on, a small color sample of your own avatar and the name read beside it are saved "
                       + "(not encrypted) to tell your messages apart on screen: never the picture or your messages. "
                       + "Review or delete them in "
                       + link("Learned data", "personalization.learnedData") + ".")
        }
        if !settings.aboutMe.isEmpty || !settings.customInstructions.isEmpty {
            out.append("What you wrote in About me and Writing habits is saved in Hunch\u{2019}s settings.")
        }
        out.append("The apps and sites you type in are listed in "
                   + link("Apps & Sites", "apps") + ", and how text is drawn in each app (sizes and positions) is saved "
                   + "to place suggestions. App names, site addresses "
                   + "and numbers only, never what you type.")
        if settings.debugLogging {
            out.append("Debug logging is on: diagnostic logs are saved in plain text on this Mac, including messages "
                       + "you type and what you dictate. Review or delete them in "
                       + link("Saved logs", "privacy.savedLogs") + ".")
        } else if logsSaved {
            out.append("Debug logging is off, but logs saved earlier are still on this Mac. Review or delete them in "
                       + link("Saved logs", "privacy.savedLogs") + ".")
        }
        return out
    }
}
