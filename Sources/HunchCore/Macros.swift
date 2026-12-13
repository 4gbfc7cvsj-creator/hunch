// Inline macros: settings types. A trigger character, then a short query, right before the caret;
// Tab takes the result. Evaluation lives in HunchMacros. Pure.
import Foundation

/// The kinds of macro, each with its own trigger character.
public enum MacroKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case math, units, dates, snippets, commands, ask, online
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .math: "Math"
        case .units: "Unit conversion"
        case .dates: "Dates and times"
        case .snippets: "Snippets"
        case .commands: "Model commands"
        case .ask: "Ask a model"
        case .online: "Online macros"
        }
    }
}

/// A user's saved text, typed by name. `text` may hold placeholders (`MacroPlaceholder`).
public struct MacroSnippet: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// Typed after the trigger, e.g. `sig`. Letters, digits, `-` and `_`.
    public var name: String
    public var text: String

    public init(id: UUID = UUID(), name: String, text: String) {
        self.id = id
        self.name = name
        self.text = text
    }
}

/// A saved prompt typed by name: the model works on text from the field.
public struct ModelMacro: Codable, Sendable, Equatable, Identifiable {
    /// What the model reads.
    public enum Input: String, Codable, Sendable, CaseIterable {
        /// The text before the trigger on its own line (paragraph).
        case paragraph
        /// All the text before the trigger that Hunch can read.
        case allAbove
    }

    /// Where the result goes.
    public enum Output: String, Codable, Sendable, CaseIterable {
        /// In place of the text it read (and the trigger).
        case replace
        /// In place of the trigger only; the text it read stays.
        case insert
    }

    public var id: UUID
    public var name: String
    /// Shown in the hint ("Fix grammar").
    public var label: String
    /// What to do with the text, sent ahead of it.
    public var instruction: String
    public var input: Input
    public var output: Output
    /// The local model (Write for me's) or a provider's model.
    public var source: PromptModel.Source
    /// Show the result in a panel first (Insert puts it in). Off: Tab puts the result straight in.
    public var review: Bool
    /// Also send what's on screen (screen awareness's latest read of the field's window) as
    /// background. Skipped quietly when screen awareness is off, blocked or has no read.
    public var readsScreen: Bool

    public init(id: UUID = UUID(), name: String, label: String, instruction: String,
                input: Input = .paragraph, output: Output = .replace, source: PromptModel.Source = .local,
                review: Bool = true, readsScreen: Bool = false) {
        self.id = id
        self.name = name
        self.label = label
        self.instruction = instruction
        self.input = input
        self.output = output
        self.source = source
        self.review = review
        self.readsScreen = readsScreen
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, label, instruction, input, output, source, review, readsScreen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        label = try c.decode(String.self, forKey: .label)
        instruction = try c.decode(String.self, forKey: .instruction)
        // A built-in's unedited old text moves to its current one.
        let savedID = id, savedText = instruction
        if let builtIn = ModelMacro.builtIns.first(where: { $0.id == savedID }),
           ModelMacro.oldBuiltInInstructions[savedID]?.contains(savedText) == true {
            instruction = builtIn.instruction
        }
        input = try c.decodeIfPresent(Input.self, forKey: .input) ?? .paragraph
        output = try c.decodeIfPresent(Output.self, forKey: .output) ?? .replace
        source = try c.decodeIfPresent(PromptModel.Source.self, forKey: .source) ?? .local
        // Saved before this setting: a built-in takes its own default, anything else reviews.
        let id = id
        review = try c.decodeIfPresent(Bool.self, forKey: .review)
            ?? (ModelMacro.builtIns.first { $0.id == id }?.review ?? true)
        readsScreen = try c.decodeIfPresent(Bool.self, forKey: .readsScreen)
            ?? (ModelMacro.builtIns.first { $0.id == id }?.readsScreen ?? false)
    }

    public var isOnline: Bool { PromptModel(name: label, prefix: "", source: source).isOnline }

    /// What a new install starts with. Fixed ids so later versions can tell them apart.
    public static let builtIns: [ModelMacro] = [
        ModelMacro(id: UUID(uuidString: "6D0A3C52-1F0B-4B8E-9C11-000000000001")!, name: "fix", label: "Fix grammar",
                   instruction: "Correct the spelling, grammar and punctuation of this text. Keep its wording, "
                       + "tone and language otherwise.", review: false),
        ModelMacro(id: UUID(uuidString: "6D0A3C52-1F0B-4B8E-9C11-000000000002")!, name: "formal", label: "Make formal",
                   instruction: "Rewrite this text in a polite, professional tone. Keep its meaning and language.",
                   review: false),
        ModelMacro(id: UUID(uuidString: "6D0A3C52-1F0B-4B8E-9C11-000000000003")!, name: "shorter", label: "Make shorter",
                   instruction: "Rewrite this text so it is about half as long. Keep the key points and its language.",
                   review: false),
        ModelMacro(id: UUID(uuidString: "6D0A3C52-1F0B-4B8E-9C11-000000000004")!, name: "tldr", label: "Summary",
                   instruction: "Summarize this text, and what's on screen if given, in one short sentence "
                       + "that starts with \"TL;DR:\". Use the text's language.",
                   input: .allAbove, output: .insert, readsScreen: true),
    ]

    /// Built-in instructions earlier versions saved, by id (unedited → updated on load).
    static let oldBuiltInInstructions: [UUID: [String]] = [
        UUID(uuidString: "6D0A3C52-1F0B-4B8E-9C11-000000000004")!: [
            "Summarize this text in one short sentence that starts with \"TL;DR:\". Use the text's language.",
        ],
    ]

    /// The most screen text a command sends (its end, nearest the field, is kept).
    public static let screenCharacterLimit = 4_000

    /// The message the model gets: the instruction, then the screen (when it reads it and there is
    /// one), then the text (left out when there is none: a screen-only run in an empty field).
    public func prompt(for text: String, screen: String? = nil) -> String {
        var out = "\(instruction)\n\nReply with only the result, nothing else."
        if readsScreen, let screen = screen?.trimmingCharacters(in: .whitespacesAndNewlines), !screen.isEmpty {
            let kept = screen.count > Self.screenCharacterLimit
                ? String(screen.suffix(Self.screenCharacterLimit)) : screen
            out += "\n\nOn screen (background, read from the window around the text):\n\(kept)"
        }
        return text.isEmpty ? out : out + "\n\nText:\n\(text)"
    }
}

/// Settings → Macros.
public struct MacroSettings: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// Trigger character per kind (`MacroKind` raw value → trigger). A missing kind uses `/`.
    /// (Files from before `kindsOn` used an empty string for a kind turned off; decoding moves that
    /// over.) At run time `effective` puts an empty trigger on each kind that is off.
    public var triggers: [String: String]
    /// On/off per kind (`MacroKind` raw value); a missing kind is on.
    public var kindsOn: [String: Bool]
    public var snippets: [MacroSnippet]
    public var commands: [ModelMacro]
    /// GIF search sends the query to KLIPY: nil until the first `/gif` asks, then the answer.
    public var gifsAllowed: Bool?
    /// Currency in unit conversion fetches exchange rates from Frankfurter: nil until the first
    /// currency query asks, then the answer (false: currency is off).
    public var currencyAllowed: Bool?
    /// `/syn` and `/ant` send the word to Datamuse: nil until the first lookup asks, then the answer.
    public var synonymsAllowed: Bool?
    /// Where `/map` links go.
    public var mapProvider: MapProvider

    public static let defaultTrigger = "/"
    /// The word typed after the GIF search trigger, then a space and the search (`/gif cats`).
    public static let gifKeyword = "gif"
    /// Online macros' other keywords: synonyms, antonyms, a map link (`/syn happy`, `/map taipei 101`).
    public static let synonymKeyword = "syn"
    public static let antonymKeyword = "ant"
    public static let mapKeyword = "map"

    public init(enabled: Bool = true, triggers: [String: String] = [:], kindsOn: [String: Bool] = [:],
                snippets: [MacroSnippet] = [], commands: [ModelMacro] = ModelMacro.builtIns, gifsAllowed: Bool? = nil,
                currencyAllowed: Bool? = nil, synonymsAllowed: Bool? = nil, mapProvider: MapProvider = .apple) {
        self.gifsAllowed = gifsAllowed
        self.currencyAllowed = currencyAllowed
        self.synonymsAllowed = synonymsAllowed
        self.mapProvider = mapProvider
        self.enabled = enabled
        self.triggers = triggers
        self.kindsOn = kindsOn
        self.snippets = snippets
        self.commands = commands
    }

    public func trigger(for kind: MacroKind) -> String {
        triggers[kind.rawValue] ?? Self.defaultTrigger
    }

    public mutating func setTrigger(_ trigger: String, for kind: MacroKind) {
        triggers[kind.rawValue] = trigger
    }

    public func isOn(_ kind: MacroKind) -> Bool { kindsOn[kind.rawValue] ?? true }

    public mutating func setOn(_ on: Bool, for kind: MacroKind) {
        kindsOn[kind.rawValue] = on ? nil : false
    }

    /// The settings the detector works with in one app or site: `kinds` and `triggers` (an app's or
    /// category's own, `MacroKind` raw value keys) win over these settings, and every kind that is
    /// off gets an empty trigger (the detector skips those).
    public func effective(kinds: [String: Bool]? = nil, triggers overrides: [String: String]? = nil) -> MacroSettings {
        var out = self
        for kind in MacroKind.allCases {
            let on = kinds?[kind.rawValue] ?? isOn(kind)
            let trigger = overrides?[kind.rawValue].flatMap { Self.isUsableTrigger($0) ? $0 : nil }
                ?? self.trigger(for: kind)
            out.triggers[kind.rawValue] = on ? trigger : ""
        }
        return out
    }

    /// Symbols a trigger can't be: `:` opens the emoji picker, and the rest are typed inside math
    /// (operators, brackets, the decimal point). `/` stays allowed: it is the default.
    static let unusableTriggerSymbols: Set<Character> = [":", "-", "+", "*", "(", ")", ".", ",", "%", "^"]

    /// Characters a trigger may be: one symbol, not a letter, digit, space, or one that clashes.
    public static func isUsableTrigger(_ trigger: String) -> Bool {
        guard trigger.count == 1, let c = trigger.first else { return false }
        return !c.isLetter && !c.isNumber && !c.isWhitespace && !unusableTriggerSymbols.contains(c)
    }

    private enum CodingKeys: String, CodingKey { case enabled, triggers, kindsOn, snippets, commands, gifsAllowed, currencyAllowed,
                                                synonymsAllowed, mapProvider }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        triggers = try c.decodeIfPresent([String: String].self, forKey: .triggers) ?? [:]
        kindsOn = try c.decodeIfPresent([String: Bool].self, forKey: .kindsOn) ?? [:]
        // Older files turned a kind off with an empty trigger: now the kind is off and keeps `/`.
        // Any other trigger that can't be used falls back to `/` and the kind stays as it was.
        for (kind, trigger) in triggers where !Self.isUsableTrigger(trigger) {
            triggers[kind] = nil
            if trigger.isEmpty { kindsOn[kind] = false }
        }
        snippets = try c.decodeIfPresent([MacroSnippet].self, forKey: .snippets) ?? []
        commands = try c.decodeIfPresent([ModelMacro].self, forKey: .commands) ?? ModelMacro.builtIns
        gifsAllowed = try c.decodeIfPresent(Bool.self, forKey: .gifsAllowed)
        currencyAllowed = try c.decodeIfPresent(Bool.self, forKey: .currencyAllowed)
        synonymsAllowed = try c.decodeIfPresent(Bool.self, forKey: .synonymsAllowed)
        mapProvider = (try? c.decodeIfPresent(MapProvider.self, forKey: .mapProvider)) ?? .apple
    }
}

/// The online lookups that ask before their first use (GIF search has its own grid question).
public enum OnlineLookup: String, Sendable, Equatable {
    case currency, synonyms
}

/// Where `/map` links open.
public enum MapProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case apple, google
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .apple: "Apple Maps"
        case .google: "Google Maps"
        }
    }
}

/// Names typed after a trigger (snippets, model commands, Ask models).
public enum MacroNames {
    /// Every name (snippets, commands, Ask) typed after `trigger`, for kinds that use it. `exceptID`: an
    /// item being edited. (At run time snippet > command > Ask: the first of two same names wins.)
    public static func names(on trigger: String, in macros: MacroSettings, asks: [PromptModel],
                             exceptID: UUID? = nil) -> [String] {
        var out: [String] = []
        if macros.trigger(for: .snippets) == trigger {
            out += macros.snippets.filter { $0.id != exceptID }.map(\.name)
        }
        if macros.trigger(for: .commands) == trigger {
            out += macros.commands.filter { $0.id != exceptID }.map(\.name)
        }
        if macros.trigger(for: .ask) == trigger {
            out += asks.filter { $0.id != exceptID }.map(\.command).filter { !$0.isEmpty }
        }
        return out
    }

    /// Names two or more macros share on one trigger (lowercased), so one hides another. `triggerOf` and
    /// `isOn` default to these settings'; an app passes its own. Sorted, each once.
    public static func clashes(in macros: MacroSettings, asks: [PromptModel],
                               triggerOf: ((MacroKind) -> String)? = nil,
                               isOn: ((MacroKind) -> Bool)? = nil) -> [String] {
        var byTrigger: [String: [String]] = [:]
        func add(_ kind: MacroKind, _ names: [String]) {
            guard isOn?(kind) ?? macros.isOn(kind) else { return }
            byTrigger[triggerOf?(kind) ?? macros.trigger(for: kind), default: []] += names.map { $0.lowercased() }
        }
        add(.snippets, macros.snippets.map(\.name))
        add(.commands, macros.commands.map(\.name))
        add(.ask, asks.map(\.command).filter { !$0.isEmpty })
        var out = Set<String>()
        for names in byTrigger.values {
            var seen = Set<String>()
            for n in names where !seen.insert(n).inserted { out.insert(n) }
        }
        return out.sorted()
    }

    /// The footer sentence for `clashes`, or nil when there are none.
    public static func clashNote(_ clashes: [String]) -> String? {
        guard !clashes.isEmpty else { return nil }
        let list = clashes.prefix(4).joined(separator: ", ") + (clashes.count > 4 ? "…" : "")
        return "Some macros share a trigger and a name (\(list)), so only one of each works: snippets win over "
            + "model commands, and those over Ask a model. Rename one, or give a kind its own trigger."
    }

    /// Built-in commands from `builtIns` that `commands` doesn't have yet (by id), skipping any whose
    /// name another command already uses on the same footing.
    public static func restorableBuiltIns(existing commands: [ModelMacro], builtIns: [ModelMacro]) -> [ModelMacro] {
        var taken = Set(commands.map { $0.name.lowercased() })
        var out: [ModelMacro] = []
        for b in builtIns where !commands.contains(where: { $0.id == b.id }) {
            guard taken.insert(b.name.lowercased()).inserted else { continue }
            out.append(b)
        }
        return out
    }

    /// A name to type for a snippet made from `text` (a learned reply): its first words in lowercase,
    /// letters and digits only, joined by "-", at most 24 characters, made unique against `taken` with a
    /// number ("on-my-way-2"). Text with no letters or digits gives "reply".
    public static func suggestedName(for text: String, taken: [String]) -> String {
        let words = text.lowercased()
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        var base = ""
        for w in words {
            let next = base.isEmpty ? w : base + "-" + w
            if next.count > 20 { break }
            base = next
            if base.split(separator: "-").count == 3 { break }
        }
        if base.isEmpty { base = words.first.map { String($0.prefix(20)) } ?? "reply" }
        let lowered = Set(taken.map { $0.lowercased() })
        guard lowered.contains(base) else { return base }
        var n = 2
        while lowered.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }

    /// Why `name` can't be saved, or nil. `taken`: the other names (any kind) on the same trigger.
    public static func problem(_ name: String, taken: [String]) -> String? {
        if name.isEmpty { return "Give it a name to type." }
        if name.count > 24 { return "Keep the name to 24 characters or fewer." }
        if !name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) {
            return "Use letters, digits, - and _ only (no spaces)."
        }
        if taken.contains(where: { $0.lowercased() == name.lowercased() }) {
            return "Another macro already uses this name."
        }
        return nil
    }
}
