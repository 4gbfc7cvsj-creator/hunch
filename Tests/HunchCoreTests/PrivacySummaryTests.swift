import Foundation
import Testing
@testable import HunchCore

@Suite struct PrivacySummaryTests {
    private func settings(learning: Bool, dictation: Bool, fixes: Bool) -> HunchSettings {
        var s = HunchSettings()
        s.learning.enabled = learning
        s.dictation.enabled = dictation
        s.dictation.learnFromFixes = fixes
        return s
    }

    @Test func neverSaysNothingIsSavedWhileFixesAreKept() {
        for learning in [false, true] {
            for dictation in [false, true] {
                for fixes in [false, true] {
                    let lines = PrivacySummary.kept(settings: settings(learning: learning, dictation: dictation,
                                                                       fixes: fixes))
                    let text = lines.joined(separator: "\n")
                    let kept = dictation && fixes
                    #expect(text.contains("dictation fix") == kept)
                    if kept { #expect(!text.contains("nothing you type is saved")) }
                    #expect(text.contains("nothing you type is saved") == (!learning && !kept))
                    // Learned words from dictation only with Learn from my writing on.
                    #expect(text.contains("added to your learned words") == (kept && learning))
                }
            }
        }
    }

    @Test func listsTheFilesWrittenWhateverTheSwitches() {
        let s = settings(learning: false, dictation: false, fixes: false)
        let text = PrivacySummary.kept(settings: s).joined()
        #expect(text.contains("listed in [Apps & Sites](hunch-settings://go/apps)"))
        #expect(text.contains("sizes and positions"))
        #expect(!text.contains("Debug logging"))
    }

    @Test func debugLoggingAndLogsLeftBehindAreMentioned() {
        var s = settings(learning: false, dictation: false, fixes: false)
        let left = PrivacySummary.kept(settings: s, logsSaved: true).joined()
        #expect(left.contains("Debug logging is off") && left.contains("Saved logs"))
        s.debugLogging = true
        let on = PrivacySummary.kept(settings: s, logsSaved: true).joined()
        #expect(on.contains("Debug logging is on") && on.contains("messages you type") && on.contains("dictate"))
        #expect(!on.contains("Debug logging is off"))
    }

    /// With learning on: screen context can be on in Discord by its own setting even with Screen Awareness
    /// off (`AppPolicy.screenContextOn`), so the note shows whenever learning is on.
    @Test func chatAvatarsWheneverLearningIsOn() {
        for screen in [false, true] {
            for learning in [false, true] {
                var s = settings(learning: learning, dictation: false, fixes: false)
                s.screenContextEnabled = screen
                let text = PrivacySummary.kept(settings: s).joined()
                #expect(text.contains("your own avatar") == learning, "screen \(screen)")
            }
        }
    }

    @Test func disclaimerNamesEveryLogKept() {
        let d = PrivacySummary.debugLoggingDisclaimer
        for part in ["AI chat and email", "screen text", "misspelling", "suggestion", "90 days", "dictated",
                     "plain text", "~/Library/Logs/Hunch"] {
            #expect(d.contains(part), "\(part)")
        }
    }
}

/// "What leaves this Mac" names every place text goes, and only those.
@Suite struct PrivacyLeavesTests {
    private func leaves(_ s: HunchSettings, auto: Bool = true) -> [PrivacySummary.Item] {
        PrivacySummary.leaves(settings: s, catalogHost: "huggingface.co", automaticUpdates: auto)
    }
    private func labels(_ s: HunchSettings) -> [String] { leaves(s).compactMap(\.label) }
    private let openAI = EndpointConfig(baseURL: URL(string: "https://api.openai.com/v1")!, model: "m",
                                        allowNonLoopback: true, provider: .openAI)
    private let ollama = EndpointConfig(baseURL: URL(string: "http://127.0.0.1:11434/v1")!, model: "m")

    @Test func localByDefault() {
        let s = HunchSettings()
        #expect(leaves(s).first?.text.hasPrefix("By default, nothing you type or say leaves this Mac") == true)
        #expect(labels(s) == ["Model downloads", "Updates"])
        #expect(leaves(s, auto: false).last?.text.contains("once a day") == false)
    }

    @Test func onlineLanguageModelCarriesWriteForMeUnlessSeparate() {
        var s = HunchSettings()
        s.engine = .endpoint
        s.endpoint = openAI
        #expect(labels(s).contains("Suggestions \u{2192} OpenAI"))
        #expect(labels(s).contains("Write for me and dictation cleanup \u{2192} OpenAI"))
        #expect(labels(s).contains("Quick replies"))
        s.useWritingModel = true
        s.writeEngine = .local
        #expect(!labels(s).contains { $0.hasPrefix("Write for me") })
    }

    /// The Local only switch is named whenever a model outside Hunch is set up (job 122).
    @Test func localOnlyRowWithAnyEndpoint() throws {
        var s = HunchSettings()
        #expect(!labels(s).contains("Local only"))
        s.engine = .endpoint
        s.endpoint = openAI
        let row = try #require(leaves(s).first { $0.label == "Local only" })
        #expect(row.text.contains("never send text to an online model"))
        #expect(row.text.contains("Hunch\u{2019}s own model"))
    }

    /// Online Write for me sends the text before the caret in the box (secrets masked); dictation cleanup doesn't.
    /// The row must not say otherwise (code-review-3 P1-4).
    @Test func onlineWriteRowSaysTheTextBeforeGoes() throws {
        var s = HunchSettings()
        s.engine = .endpoint
        s.endpoint = openAI
        let row = try #require(leaves(s).first { $0.label?.hasPrefix("Write for me") == true })
        #expect(!row.text.contains("before the cursor."))
        #expect(row.text.contains("text before it in the box"))
        #expect(row.text.contains("Never screen text or the text after the cursor"))
    }

    /// The box's label goes online (a chat placeholder can name the person), and so does the thread-tone note
    /// (the user, 2026-12-04: keep both, say so).
    @Test func onlineSuggestionsRowNamesLabelAndTone() throws {
        var s = HunchSettings()
        s.engine = .endpoint
        s.endpoint = openAI
        let row = try #require(leaves(s).first { $0.label?.hasPrefix("Suggestions") == true })
        #expect(row.text.contains("label or placeholder"))
        #expect(row.text.contains("tone"))
    }

    @Test func localServerStaysOnThisMac() {
        var s = HunchSettings()
        s.engine = .endpoint
        s.endpoint = ollama
        #expect(labels(s).contains("127.0.0.1 on this Mac"))
        #expect(!labels(s).contains { $0.contains("\u{2192}") })
    }

    @Test func directPromptsAndKeys() {
        var s = HunchSettings()
        s.directPrompts = [PromptModel(name: "Ask Claude", prefix: "$\\", source: .endpoint(openAI)),
                           PromptModel(name: "Local", prefix: "$$", source: .local)]
        s.providers = [ProviderAccount(kind: .openAI, baseURL: openAI.baseURL)]
        #expect(labels(s).contains("Ask a model \u{2192} Ask Claude"))
        #expect(!labels(s).contains("Ask a model \u{2192} Local"))
        #expect(labels(s).contains("API keys"))
    }

    /// A model command with "Also read the screen" sends screen text online: the row must say so.
    @Test func onlineCommandReadingTheScreenSaysSo() throws {
        var s = HunchSettings()
        s.macros.commands = [ModelMacro(name: "tldr", label: "TL;DR", instruction: "Sum up.", input: .allAbove,
                                        source: .endpoint(openAI), readsScreen: true),
                             ModelMacro(name: "fix", label: "Fix", instruction: "Fix.", source: .endpoint(openAI))]
        let screen = try #require(leaves(s).first { $0.label?.contains("tldr") == true })
        #expect(screen.text.contains("text on screen"))
        let plain = try #require(leaves(s).first { $0.label?.contains("fix") == true })
        #expect(!plain.text.contains("screen"))
    }
}
