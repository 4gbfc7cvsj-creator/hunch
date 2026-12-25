import Foundation
import HunchCore

/// Settings search: what can be found (every setting row, plus the per-app settings an app, site or
/// category can override) and how a query ranks it. The Settings window draws the results and
/// jumps to them; each `anchor` matches a `.searchAnchor(_:)` on a row there.
///
/// An anchor is "<pane>.<name>"; the part before the dot is the pane's raw name ("general",
/// "apps"…). Adding a searchable row means adding one line here.
public enum SettingsSearch {

    /// A row that is only drawn while some other setting is on.
    public enum Requirement: Sendable, Equatable {
        case suggestionsOn, autocorrectOn, autocorrectAutomatic, autocorrectQuotes, dictationOn, strongAutocorrect, voiceInstructionsOn, suggestedRepliesOn, conversationOn,
             conversationSendsAlone, conversationSummarizes

        public func isMet(_ s: HunchSettings) -> Bool {
            switch self {
            case .suggestionsOn: s.enabled
            case .autocorrectOn: s.autocorrectEnabled
            case .autocorrectAutomatic: s.autocorrectEnabled && s.autocorrectAction == .fix
            case .autocorrectQuotes: s.autocorrectEnabled && s.autocorrectAction != .underline
            case .dictationOn: s.dictation.enabled
            case .strongAutocorrect: s.autocorrectEnabled && s.autocorrectAction.allowsStrong && s.autocorrectStrength == .strong
            case .voiceInstructionsOn: s.experimentalVoiceInstructions
            case .suggestedRepliesOn: s.enabled && s.suggestedRepliesEnabled
            case .conversationOn: s.conversation.enabled
            case .conversationSendsAlone: s.conversation.enabled && !s.conversation.confirmBeforeSend
            case .conversationSummarizes: s.conversation.enabled && s.conversation.summarize
            }
        }

        /// The switch to change first with `s`, and the words that say so.
        public func gate(_ s: HunchSettings) -> (anchor: String, hint: String) {
            switch self {
            case .conversationSendsAlone where s.conversation.enabled:
                return ("dictation.conversationConfirm", "Turn off Confirm before send to see it")
            case .conversationSummarizes where s.conversation.enabled:
                return ("dictation.conversationSummarize", "Turn on Summarize long replies to see it")
            case .autocorrectAutomatic where s.autocorrectEnabled:
                return ("autocorrect.action", "Choose Fix it for me to see it")
            case .autocorrectQuotes where s.autocorrectEnabled:
                return ("autocorrect.action", "Choose Show the fix or Fix it for me to see it")
            default:
                return (gate.anchor, "Turn on \(gate.name) to see it")
            }
        }

        private var gate: (anchor: String, name: String) {
            switch self {
            case .suggestionsOn: ("suggestions.enabled", "Suggestions")
            case .autocorrectOn, .autocorrectAutomatic, .autocorrectQuotes: ("autocorrect.suggest", "Autocorrect")
            case .dictationOn: ("dictation.enabled", "Dictation")
            case .strongAutocorrect: ("autocorrect.strength", "Strong autocorrect")
            case .voiceInstructionsOn: ("dictation.voiceInstructions", "Voice instructions")
            case .suggestedRepliesOn: ("suggestions.suggestedReplies", "Quick replies")
            case .conversationOn, .conversationSendsAlone, .conversationSummarizes: ("dictation.conversation", "Voice conversation")
            }
        }
    }

    /// One setting row in a pane.
    public struct Entry: Sendable, Identifiable, Equatable {
        public let anchor: String
        public let title: String
        /// The section it sits in, shown in the result's path; nil when the pane has no sections.
        public let section: String?
        public let keywords: [String]
        public let requires: Requirement?
        public var id: String { anchor }
        public var pane: String { SettingsSearch.pane(of: anchor) }

        public init(_ anchor: String, _ title: String, section: String? = nil, keywords: [String] = [],
                    requires: Requirement? = nil) {
            self.anchor = anchor
            self.title = title
            self.section = section
            self.keywords = keywords
            self.requires = requires
        }
    }

    /// A setting an app, site or category can set for itself in Apps & Sites.
    public struct PlaceSetting: Sendable, Identifiable {
        public let anchor: String
        public let title: String
        public let keywords: [String]
        /// True when the patch changes this setting from Default.
        public let isSet: @Sendable (AppPolicyPatch) -> Bool
        public var id: String { anchor }

        public init(_ anchor: String, _ title: String, keywords: [String] = [],
                    isSet: @escaping @Sendable (AppPolicyPatch) -> Bool) {
            self.anchor = anchor
            self.title = title
            self.keywords = keywords
            self.isSet = isSet
        }
    }

    public static func pane(of anchor: String) -> String {
        String(anchor.prefix { $0 != "." })
    }

    // MARK: Ranking

    /// Lower is better; nil = no match. Every word of the query must be found in the title, a
    /// keyword or the context (section and pane names). Case and accents are ignored.
    public static func score(_ query: String, title: String, keywords: [String] = [],
                             context: [String] = []) -> Int? {
        let q = fold(query)
        let words = q.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        let t = fold(title)
        let titleWords = splitWords(t)
        let keys = keywords.map(fold)
        let keyWords = keys.flatMap(splitWords)
        let contextWords = context.map(fold).flatMap(splitWords)
        var total = 0
        for word in words {
            let best: Int
            if titleWords.contains(where: { $0.hasPrefix(word) }) { best = 1 }
            else if word.count >= 3 && t.contains(word) { best = 3 }
            else if keyWords.contains(where: { $0.hasPrefix(word) }) { best = 4 }
            else if word.count >= 3 && keys.contains(where: { $0.contains(word) }) { best = 6 }
            else if contextWords.contains(where: { $0.hasPrefix(word) }) { best = 8 }
            else { return nil }
            total += best
        }
        // The whole query starting the title ranks first ("sugg" → "Suggestions"), then a title
        // that starts with it at a word, e.g. "length" → "Suggestion length".
        if t.hasPrefix(q) { total -= 10 } else if t.contains(" " + q) { total -= 5 }
        return total
    }

    /// Entries matching the query, best first.
    public static func search(_ query: String, in list: [Entry] = entries,
                              paneTitles: [String: String] = [:]) -> [Entry] {
        list.compactMap { e -> (Entry, Int)? in
            let context = [e.section, paneTitles[e.pane]].compactMap { $0 }
            return score(query, title: e.title, keywords: e.keywords, context: context).map { (e, $0) }
        }
        .sorted {
            if $0.1 != $1.1 { return $0.1 < $1.1 }
            if $0.0.title.count != $1.0.title.count { return $0.0.title.count < $1.0.title.count }
            return $0.0.title < $1.0.title
        }
        .map(\.0)
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "\u{2019}", with: "'")
    }

    private static func splitWords(_ s: String) -> [String] {
        s.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // MARK: The index

    public static let entries: [Entry] = general + suggestions + dictation + personalization + autocorrect + macros + appearance
        + shortcuts + models + privacy + about

    private static let macros: [Entry] = [
        Entry("macros.enabled", "Macros", keywords: ["slash", "commands", "calculator", "math", "text expansion",
                                                     "shortcuts", "turn off"]),
        Entry("macros.category", "Category", section: "Category",
              keywords: ["triggers", "slash", "character", "prefix", "=", "math", "units", "turn off"]),
        Entry("macros.dates", "Date and time formats", section: "Category",
              keywords: ["dates", "times", "format codes", "yyyy", "mmdd", "24h"]),
        Entry("macros.snippets", "Snippets", section: "Category",
              keywords: ["text expansion", "signature", "templates", "placeholders", "clipboard"]),
        Entry("macros.commands", "Model commands", section: "Category",
              keywords: ["fix", "grammar", "formal", "shorter", "summary", "tldr", "rewrite", "prompt"]),
        Entry("macros.examples", "Examples", section: "Examples", keywords: ["date", "units", "convert", "today"]),
        Entry("macros.ask", "Ask a model", section: "Category",
              keywords: ["direct prompts", "prefix", "prompt", "online", "openai", "anthropic", "claude", "gemini",
                         "deepseek", "openrouter", "api key", "ask"]),
        Entry("macros.online", "Online macros", section: "Category",
              keywords: ["gif", "gifs", "giphy", "klipy", "search", "animated", "online", "api key"]),
    ]

    private static let general: [Entry] = [
        Entry("general.openAtLogin", "Open at login", section: "Startup",
              keywords: ["launch", "startup", "login items", "boot"]),
        Entry("general.updates", "Check for Updates", section: "Updates",
              keywords: ["update", "upgrade", "new version", "release", "version"]),
        Entry("general.automaticUpdates", "Check for updates automatically", section: "Updates",
              keywords: ["auto update", "automatic", "upgrade", "new version"]),
        Entry("general.addApps", "Add apps automatically", section: "Apps",
              keywords: ["new apps", "card", "chip", "onboarding", "uncategorized", "start off"]),
        Entry("general.welcomeTour", "Welcome tour",
              keywords: ["onboarding", "tutorial", "introduction", "help"]),
    ]

    private static let suggestions: [Entry] = [
        Entry("suggestions.enabled", "Suggestions", section: "Suggestions",
              keywords: ["autocomplete", "completions", "predictions", "turn off", "enable", "disable"]),
        Entry("suggestions.midSentence", "Mid-sentence suggestion", section: "Suggestions",
              keywords: ["mid-line", "middle", "inside text"], requires: .suggestionsOn),
        Entry("suggestions.heldBackHint", "Show blurred text when uncertain", section: "Suggestions",
              keywords: ["blur", "placeholder", "thinking", "unsure", "confidence", "held back"],
              requires: .suggestionsOn),
        Entry("suggestions.suggestedReplies", "Quick replies", section: "Suggestions",
              keywords: ["reply", "replies", "answer", "respond", "empty field", "suggested replies"],
              requires: .suggestionsOn),
        Entry("suggestions.suggestedRepliesLayout", "Quick replies layout", section: "Suggestions",
              keywords: ["reply", "replies", "bubble", "chips", "horizontal", "vertical", "inline", "layout"],
              requires: .suggestedRepliesOn),
        Entry("suggestions.trailingSpace", "Trailing space", section: "Suggestions",
              keywords: ["accept", "space after word"], requires: .suggestionsOn),
        Entry("suggestions.trailingPunctuation", "Include trailing punctuation", section: "Suggestions",
              keywords: ["accept", "comma", "period"], requires: .suggestionsOn),
        Entry("suggestions.escape", "Esc key", section: "Suggestions",
              keywords: ["escape", "dismiss", "hide suggestion"], requires: .suggestionsOn),
        Entry("suggestions.emoji", "Emoji suggestions", section: "Suggestions",
              keywords: ["emoji", "colon", "smiley"], requires: .suggestionsOn),
        Entry("suggestions.skinTone", "Skin tone", section: "Suggestions",
              keywords: ["emoji"], requires: .suggestionsOn),
        Entry("suggestions.alsoYellow", "Also offer yellow", section: "Suggestions",
              keywords: ["emoji", "skin tone"], requires: .suggestionsOn),
        Entry("suggestions.emojiPeople", "People", section: "Suggestions",
              keywords: ["emoji", "gender"], requires: .suggestionsOn),
        Entry("suggestions.dynamicLength", "Dynamic length", section: "Advanced",
              keywords: ["words", "confidence", "automatic"], requires: .suggestionsOn),
        Entry("suggestions.length", "Suggestion length", section: "Advanced",
              keywords: ["words", "short", "long", "how many words"], requires: .suggestionsOn),
        Entry("suggestions.startAfter", "Start suggesting after", section: "Advanced",
              keywords: ["minimum words", "first words", "delay", "auto", "context"], requires: .suggestionsOn),
        Entry("suggestions.pause", "Wait for pause", section: "Advanced",
              keywords: ["debounce", "delay", "battery", "gpu", "typing speed"], requires: .suggestionsOn),
        Entry("suggestions.stream", "Stream suggestions", section: "Advanced",
              keywords: ["streaming", "faster", "partial", "show while writing"], requires: .suggestionsOn),
        Entry("suggestions.chatShorthand", "Use my chat shorthand", section: "Advanced",
              keywords: ["shorthand", "abbreviations", "slang", "rn", "casual", "texting"], requires: .suggestionsOn),
        Entry("suggestions.confidence", "Suggestion confidence", section: "Advanced",
              keywords: ["threshold", "unsure", "floor", "probability", "quality"], requires: .suggestionsOn),
        Entry("suggestions.screenAmount", "Screen text amount", section: "Advanced",
              keywords: ["tokens", "screen context", "screen awareness"], requires: .suggestionsOn),
    ]

    private static let dictation: [Entry] = [
        Entry("dictation.enabled", "Dictation", section: "Dictation",
              keywords: ["voice", "speech", "speak", "microphone", "whisper"]),
        Entry("dictation.cleanupOn", "AI cleanup", section: "Dictation",
              keywords: ["dictation", "filler", "punctuation", "voice"], requires: .dictationOn),
        Entry("dictation.cleanupLevel", "Cleanup", section: "Dictation",
              keywords: ["dictation", "light", "standard", "thorough", "polished", "voice"], requires: .dictationOn),
        Entry("dictation.offerPolish", "Offer Polish", section: "Dictation",
              keywords: ["dictation", "write for me", "sparkles"], requires: .dictationOn),
        Entry("dictation.liveWords", "Show words as you speak", section: "Dictation",
              keywords: ["dictation", "live", "transcription", "preview", "words"], requires: .dictationOn),
        Entry("dictation.instantWords", "Fill in rough words right away", section: "Dictation",
              keywords: ["dictation", "live", "instant", "apple", "speech recognition", "fast"], requires: .dictationOn),
        Entry("dictation.voiceInstructions", "Voice instructions for Write for me", section: "Voice instructions",
              keywords: ["voice", "speak", "experimental", "translate"]),
        Entry("dictation.conversation", "Voice conversation", section: "Voice conversation (experimental)",
              keywords: ["voice", "talk", "read aloud", "speak", "hands-free", "experimental"]),
        Entry("dictation.conversationConfirm", "Confirm before send", section: "Voice conversation (experimental)",
              keywords: ["voice", "conversation", "send", "read back"], requires: .conversationOn),
        Entry("dictation.conversationEndWithShortcut", "End my answer with the dictation shortcut", section: "Voice conversation (experimental)",
              keywords: ["voice", "conversation", "shortcut", "stop", "pause"], requires: .conversationOn),
        Entry("dictation.conversationSilence", "End my turn after", section: "Voice conversation (experimental)",
              keywords: ["voice", "conversation", "silence", "pause"], requires: .conversationOn),
        Entry("dictation.conversationSendDelay", "Send after", section: "Voice conversation (experimental)",
              keywords: ["voice", "conversation", "send", "wait", "delay"], requires: .conversationSendsAlone),
        Entry("dictation.conversationColors", "Colors", section: "Voice conversation (experimental)",
              keywords: ["voice", "conversation", "color", "line", "glow", "indicator"], requires: .conversationOn),
        Entry("dictation.conversationSummarize", "Summarize long replies", section: "Voice conversation (experimental)",
              keywords: ["voice", "conversation", "summary", "summarize", "long", "read"], requires: .conversationOn),
        Entry("dictation.conversationSummarizeAfter", "Summarize replies longer than", section: "Voice conversation (experimental)",
              keywords: ["voice", "conversation", "summary", "length", "seconds"], requires: .conversationSummarizes),
        Entry("dictation.conversationVoice", "Voice", section: "Voice conversation (experimental)",
              keywords: ["voice", "conversation", "premium", "enhanced", "text to speech", "read aloud"], requires: .conversationOn),
        Entry("dictation.conversationSpeed", "Speed", section: "Voice conversation (experimental)",
              keywords: ["voice", "conversation", "rate", "read aloud"], requires: .conversationOn),
    ]

    /// Anchors that moved, so older `hunch://settings?setting=` links still land on the row.
    public static let movedAnchors: [String: String] = {
        var map: [String: String] = [
            "general.suggestions": "suggestions.enabled",
            "general.dictation": "dictation.enabled",
            "personalization.screenAmount": "suggestions.screenAmount",
            "privacy.console": "privacy.troubleshooting",
            "privacy.interceptors": "privacy.troubleshooting",
        ]
        for name in ["midSentence", "heldBackHint", "suggestedReplies", "suggestedRepliesLayout", "trailingSpace",
                     "trailingPunctuation", "escape", "emoji", "skinTone", "alsoYellow", "emojiPeople",
                     "dynamicLength", "length", "startAfter", "pause", "stream", "confidence"] {
            map["general." + name] = "suggestions." + name
        }
        for name in ["cleanupOn", "cleanupLevel", "offerPolish", "voiceInstructions"] {
            map["general." + name] = "dictation." + name
        }
        return map
    }()

    private static let personalization: [Entry] = [
        Entry("personalization.personalInfo", "Personal info", section: "About me",
              keywords: ["name", "privacy", "me"]),
        Entry("personalization.aboutMe", "About me",
              keywords: ["bio", "role", "profile", "job", "who I am"]),
        Entry("personalization.howIWrite", "Writing habits", section: "About me",
              keywords: ["how I write", "style", "custom instructions", "voice", "languages", "spelling"]),
        Entry("personalization.styles", "Suggestion styles",
              keywords: ["casual", "formal", "tone", "style", "shortcut"],
              requires: .suggestionsOn),
        Entry("personalization.windowTitle", "Window title", section: "Suggestions context",
              keywords: ["context", "privacy"], requires: .suggestionsOn),
        Entry("personalization.clipboard", "Recent clipboard", section: "Suggestions context",
              keywords: ["context", "copy", "paste", "pasteboard"], requires: .suggestionsOn),
        Entry("personalization.screenAwareness", "Screen awareness", section: "Suggestions context",
              keywords: ["screen context", "screen text", "nearby text", "ocr"], requires: .suggestionsOn),
        Entry("personalization.learnWords", "Learn words and phrases", section: "Suggestions context",
              keywords: ["learning", "vocabulary", "history", "names", "jargon"], requires: .suggestionsOn),
        Entry("personalization.wordChoice", "Personalize word choice", section: "Suggestions context",
              keywords: ["learning strength", "learned words"], requires: .suggestionsOn),
        Entry("personalization.learnStyle", "Learn writing style", section: "Suggestions context",
              keywords: ["learning", "examples", "sound like me"], requires: .suggestionsOn),
        Entry("personalization.learnFromFixes", "Learn from fixes", section: "Dictation learning",
              keywords: ["dictation", "mishearing", "learning"], requires: .dictationOn),
        Entry("personalization.learnedData", "Learned data",
              keywords: ["delete", "history", "learned words", "vocabulary", "add word", "often mistyped", "typos", "learned replies", "usual answers", "avatar", "discord"]),
    ]

    private static let autocorrect: [Entry] = [
        Entry("autocorrect.suggest", "Autocorrect", section: "Corrections",
              keywords: ["suggest corrections", "spelling", "typos", "spell check"]),
        Entry("autocorrect.action", "When Hunch finds a mistake", section: "Corrections",
              keywords: ["autocorrect", "auto fix", "spelling", "apply corrections automatically", "underline it",
                         "show the fix", "fix it for me", "dotted line"], requires: .autocorrectOn),
        Entry("autocorrect.unsure", "Underline the ones it isn\u{2019}t sure about", section: "Corrections",
              keywords: ["dotted line", "guesses", "unsure", "autocorrect"], requires: .autocorrectAutomatic),
        Entry("autocorrect.redLines", "Hide macOS\u{2019}s red lines", section: "Corrections",
              keywords: ["red underline", "red squiggle", "check spelling while typing", "spell check"], requires: .autocorrectOn),
        Entry("autocorrect.strength", "Autocorrect strength", section: "Strength",
              keywords: ["light", "balanced", "strong", "rewrite", "spell checker"], requires: .autocorrectOn),

        Entry("autocorrect.capitalization", "Auto-capitalization", section: "Customizations",
              keywords: ["capital letters", "uppercase", "caps"], requires: .autocorrectOn),
        Entry("autocorrect.punctuation", "Fix punctuation", section: "Customizations",
              keywords: ["period", "comma", "apostrophe"], requires: .autocorrectOn),
        Entry("autocorrect.confused", "Fix commonly confused words", section: "Customizations",
              keywords: ["their there", "grammar", "real-word"], requires: .autocorrectOn),
        Entry("autocorrect.shorthand", "Allow chat shorthand", section: "Customizations",
              keywords: ["lol", "slang", "abbreviations", "informal"], requires: .autocorrectOn),
        Entry("autocorrect.quotes", "Fix quotes", section: "Customizations",
              keywords: ["quotation marks", "quoted", "literal", "as typed"], requires: .autocorrectQuotes),
        Entry("autocorrect.undoGesture", "Undo a fix with", section: "Advanced",
              keywords: ["undo", "backspace", "double tap", "double backspace", "revert fix", "command z",
                         "cmd z", "speed"],
              requires: .autocorrectAutomatic),
        Entry("autocorrect.rewritePause", "Reread after a pause of", section: "Advanced",
              keywords: ["strong", "rewrite", "delay"], requires: .strongAutocorrect),
    ]

    /// The search anchor of one effect's row in Appearance ("decode" → "appearance.effectDecode").
    public static func effectAnchor(_ raw: String) -> String {
        "appearance.effect" + raw.prefix(1).uppercased() + raw.dropFirst()
    }

    /// The effects Appearance lists (`PopInAnimation` raw value and the name shown), so each can be
    /// found by name. Keep in step with `AppearancePane.effects` and `AppearancePane.name(_:)`.
    public static let effects: [(raw: String, name: String, keywords: [String])] = [
        ("none", "None", ["no animation", "off"]),
        ("fade", "Fade in", []),
        ("materialize", "Materialize", []),
        ("typewriter", "Typewriter", []),
        ("ghost", "Spooky", ["ghost"]),
        ("decode", "Matrix", ["decode", "code"]),
        ("neon", "Neon", []),
        ("ocean", "Ocean", []),
        ("stardust", "Stardust", ["sparkle"]),
        ("ember", "Ember", ["fire"]),
        ("cyberpunk", "Cyberpunk", ["glitch"]),
        ("wisteria", "Wisteria", []),
        ("autumn", "Autumn", ["leaves"]),
        ("winter", "Winter", ["snow"]),
        ("custom", "Custom", ["build your own"]),
    ]

    private static let appearance: [Entry] = [
        Entry("appearance.preview", "Preview", section: "Effects", keywords: ["replay", "animation"]),
        Entry("appearance.effects", "Effects",
              keywords: ["animation", "pop-in", "fade", "style", "motion"]),
    ] + effects.map {
        Entry(effectAnchor($0.raw), $0.name, section: "Effects", keywords: $0.keywords)
    } + [
        Entry("appearance.color", "Color", section: "Color",
              keywords: ["custom color", "tint", "grey", "gray", "accent", "suggestion color"]),
        Entry("appearance.strength", "Strength", section: "Color",
              keywords: ["opacity", "transparency", "faint", "visibility"]),
        Entry("appearance.dictation", "In dictation", section: "Also use the effect",
              keywords: ["effect", "animation"]),
        Entry("appearance.writeForMe", "In Write for me", section: "Also use the effect",
              keywords: ["effect", "animation", "draft"]),
        Entry("appearance.quickReplies", "In quick replies", section: "Also use the effect",
              keywords: ["effect", "animation", "suggested replies"]),
        Entry("appearance.appIcon", "App icon", section: "Icons",
              keywords: ["icon", "dock", "finder", "cat", "color"]),
        Entry("appearance.menuBarIcon", "Menu bar icon", section: "Icons",
              keywords: ["icon", "status bar", "menu bar", "cat", "paw", "glyph"]),
    ]

    private static let shortcuts: [Entry] = [
        Entry("shortcuts.acceptWord", "Accept next word", keywords: ["hotkey", "keyboard", "tab", "key"]),
        Entry("shortcuts.acceptAll", "Accept whole suggestion", keywords: ["hotkey", "keyboard", "tab", "key"]),
        Entry("shortcuts.styleNext", "Next suggestion style", keywords: ["hotkey", "keyboard", "casual", "tone"]),
        Entry("shortcuts.stylePrevious", "Previous suggestion style", keywords: ["hotkey", "keyboard", "formal", "tone"]),
        Entry("shortcuts.writeForMe", "Write for me", keywords: ["hotkey", "keyboard", "draft", "polish"]),
        Entry("shortcuts.dictation", "Dictation shortcut", keywords: ["hotkey", "keyboard", "voice"]),
        Entry("shortcuts.voiceInstruction", "Voice instruction shortcut",
              keywords: ["hotkey", "keyboard", "experimental"], requires: .voiceInstructionsOn),
        Entry("shortcuts.conversation", "Voice conversation shortcut",
              keywords: ["hotkey", "keyboard", "experimental", "talk"], requires: .conversationOn),
    ]

    private static let models: [Entry] = [
        Entry("model.dynamicPower", "Dynamic Power Mode", section: "Performance",
              keywords: ["battery", "efficiency", "low power", "gpu", "heat", "memory"]),
        Entry("model.autocomplete", "Language Model",
              keywords: ["llm", "model", "gguf", "download", "hugging face", "endpoint", "server", "api"]),
        Entry("model.writing", "Writing Model",
              keywords: ["separate writing model", "write for me", "llm", "endpoint"]),
        Entry("model.separateWriting", "Separate writing model", section: "Writing Model",
              keywords: ["write for me", "instruct", "drafts"]),
        Entry("model.speechToText", "Speech to Text",
              keywords: ["whisper", "dictation model", "voice"]),
        Entry("model.providers", "Providers",
              keywords: ["api key", "online", "openai", "anthropic", "gemini", "deepseek", "openrouter", "ollama",
                         "server", "endpoint", "key"]),
        Entry("model.folder", "Models folder", keywords: ["location", "rescan", "directory", "path"]),
    ]

    private static let privacy: [Entry] = [
        Entry("privacy.permissions", "Permissions",
              keywords: ["accessibility", "input monitoring", "screen recording", "microphone"]),
        Entry("privacy.privacy", "Privacy", keywords: ["what Hunch sees", "data", "stored"]),
        Entry("privacy.debugLogging", "Debug logging", section: "Diagnostics",
              keywords: ["logs", "alignment check", "eval captures", "typing samples", "suggestion outcomes",
                         "dictation log"]),
        Entry("privacy.savedLogs", "Saved logs", section: "Diagnostics",
              keywords: ["logs", "eval captures", "typing samples", "outcomes", "dictation log", "delete log",
                         "show in finder"]),
        Entry("privacy.troubleshooting", "Troubleshooting", section: "Diagnostics",
              keywords: ["diagnostic console", "debug", "requests", "prompt", "apps that intercept keys",
                         "secure input", "key tap", "keyboard", "conflict"]),
    ]

    private static let about: [Entry] = [
        Entry("about.version", "Version", keywords: ["update", "build"]),
        Entry("about.licenses", "License notices", section: "Acknowledgements",
              keywords: ["acknowledgements", "open source", "credits"]),
    ]

    // MARK: Per-app settings

    /// Anchors in the Apps & Sites editor, matching its row titles.
    public static let placeSettings: [PlaceSetting] = [
        PlaceSetting("apps.suggestions", "Suggestions", keywords: ["autocomplete", "turn off"]) { $0.enabled != nil },
        PlaceSetting("apps.searchFields", "Search fields suggestions") { $0.excludeSearchFields != nil },
        PlaceSetting("apps.suggestedReplies", "Quick replies", keywords: ["replies", "reply bubble", "suggested replies"]) {
            $0.suggestedRepliesAllowed != nil
        },
        PlaceSetting("apps.autocorrect", "Autocorrect", keywords: ["suggest corrections", "spelling"]) {
            $0.autocorrectEnabled != nil
        },
        PlaceSetting("apps.autocorrectStrength", "Autocorrect strength", keywords: ["autocorrect"]) {
            $0.autocorrectStrength != nil
        },
        PlaceSetting("apps.mistakeAction", "When Hunch finds a mistake",
                     keywords: ["autocorrect", "apply corrections automatically", "underline", "fix it for me"]) {
            $0.autocorrectAction != nil || $0.fixAutomaticallyAllowed != nil
        },
        PlaceSetting("apps.capitalization", "Auto-capitalization", keywords: ["autocorrect", "caps"]) {
            $0.autoCapitalizationAllowed != nil
        },
        PlaceSetting("apps.punctuation", "Fix punctuation", keywords: ["autocorrect"]) { $0.fixesPunctuation != nil },
        PlaceSetting("apps.confused", "Fix commonly confused words", keywords: ["autocorrect"]) {
            $0.fixConfusedWordsAllowed != nil
        },
        PlaceSetting("apps.quotes", "Fix quotes", keywords: ["autocorrect", "quotation marks", "literal"]) {
            $0.fixesQuotes != nil
        },
        PlaceSetting("apps.shorthand", "Allow chat shorthand", keywords: ["autocorrect", "slang"]) {
            $0.leavesChatShorthand != nil
        },
        PlaceSetting("apps.textReplacements", "Apply text replacements", keywords: ["autocorrect", "expansion"]) {
            $0.appliesTextReplacements != nil
        },
        PlaceSetting("apps.length", "Suggestion length", keywords: ["words"]) {
            $0.length != nil || $0.dynamicLength != nil || $0.maxWordsOverride != nil
        },
        PlaceSetting("apps.dynamicLength", "Dynamic length", keywords: ["words", "confidence", "automatic"]) {
            $0.dynamicLength != nil
        },
        PlaceSetting("apps.start", "Start suggesting after", keywords: ["suggestion start", "minimum words"]) {
            $0.minWordsBeforeSuggesting != nil
        },
        PlaceSetting("apps.acceptWord", "Accept word with", keywords: ["tab", "key", "shortcut"]) {
            $0.acceptWordKey != nil || $0.tabAcceptEnabled != nil
        },
        PlaceSetting("apps.acceptAll", "Accept all with", keywords: ["tab", "key", "shortcut"]) {
            $0.acceptFullKey != nil
        },
        PlaceSetting("apps.midSentence", "Mid-sentence suggestion", keywords: ["mid-line"]) { $0.midLineEnabled != nil },
        PlaceSetting("apps.emoticon", "Emoticon to emoji", keywords: ["smiley"]) { $0.emoticonEmojiEnabled != nil },
        PlaceSetting("apps.emoji", "Emoji", keywords: ["emoji suggestions"]) { $0.emojiSearchEnabled != nil },
        PlaceSetting("apps.macros", "Macros", keywords: ["slash", "snippets", "math", "commands"]) {
            $0.macrosEnabled != nil
        },
        PlaceSetting("apps.macroKinds", "Macro kinds and triggers", keywords: ["slash", "snippets", "math", "commands", "triggers"]) {
            $0.macroKinds != nil || $0.macroTriggers != nil
        },
        PlaceSetting("apps.smartQuotes", "Smart quotes", keywords: ["curly quotes"]) { $0.smartQuotesEnabled != nil },
        PlaceSetting("apps.shell", "Suggest shell commands", keywords: ["terminal", "command line"]) {
            $0.shellCommandMode != nil || $0.shellCommandsEnabled != nil
        },
        PlaceSetting("apps.writeShape", "Write for me", keywords: ["shape", "email", "message", "draft"]) {
            $0.writeShape != nil || $0.writeCustomShapeID != nil
        },
        PlaceSetting("apps.insertion", "Insertion method", keywords: ["paste", "type it"]) { $0.insertion != nil },
        PlaceSetting("apps.nonBreakingSpaces", "Use non-breaking spaces", keywords: ["advanced insertion"]) {
            $0.nonBreakingSpaces != nil
        },
        PlaceSetting("apps.spaceAsKey", "Space as keypress", keywords: ["advanced insertion"]) {
            $0.spaceAsKeyEvent != nil
        },
        PlaceSetting("apps.backspaceAfterPaste", "Backspace after paste", keywords: ["advanced insertion"]) {
            $0.backspaceAfterPaste != nil
        },
        PlaceSetting("apps.localOnly", "Local only",
                     keywords: ["keep on this mac", "offline", "online model", "privacy", "on-device"]) {
            $0.engineOverride == .local
        },
        PlaceSetting("apps.screenContext", "Allow screen context", keywords: ["screen awareness"]) {
            $0.screenContextAllowed != nil
        },
        PlaceSetting("apps.learning", "Learning", keywords: ["learn words"]) { $0.learningAllowed != nil },
        PlaceSetting("apps.personalInfo", "Personal info", keywords: ["about me", "name"]) {
            $0.personalInfoAllowed != nil
        },
        PlaceSetting("apps.tone", "Tone", keywords: ["style", "formal", "casual", "how I write"]) {
            $0.tone != nil
        },
        PlaceSetting("apps.instructions", "Notes", keywords: ["instructions", "custom instructions", "context"]) {
            $0.customInstructions != nil
        },
        PlaceSetting("apps.display", "Suggestion display", keywords: ["inline", "below the line", "mirror"]) {
            $0.overlay != nil
        },
        PlaceSetting("apps.look", "Look", keywords: ["own look", "appearance", "color", "effect"]) {
            $0.appearance != nil
        },
        PlaceSetting("apps.textSize", "Text size", keywords: ["advanced appearance", "font size"]) {
            $0.fontSizeAdjustmentFactor != nil
        },
        PlaceSetting("apps.verticalOffset", "Vertical offset", keywords: ["advanced appearance", "alignment"]) {
            $0.verticalAlignmentOffset != nil
        },
    ]

    /// Where a jump to `anchor` (from a `hunch://settings?setting=` link) goes: the row itself, or
    /// the switch that shows it while that switch is off. Nil for an anchor no row has.
    public static func jumpTarget(_ anchor: String, settings: HunchSettings) -> String? {
        let anchor = movedAnchors[anchor] ?? anchor
        if placeSettings.contains(where: { $0.anchor == anchor }) { return anchor }
        guard let entry = entries.first(where: { $0.anchor == anchor }) else { return nil }
        if let req = entry.requires, !req.isMet(settings) { return req.gate(settings).anchor }
        return anchor
    }

    /// Anchors in the Apps & Sites editor that sit inside a closed-by-default disclosure group.
    public static let advancedInsertionAnchors: Set<String> =
        ["apps.nonBreakingSpaces", "apps.spaceAsKey", "apps.backspaceAfterPaste"]
    public static let advancedAppearanceAnchors: Set<String> = ["apps.textSize", "apps.verticalOffset"]
}
