import Foundation

/// "When Hunch finds a mistake" (Settings → Autocorrect; apps, sites and categories can override it).
/// `docs/features/autocorrect-underline.md`.
public enum AutocorrectAction: String, Codable, Sendable, CaseIterable, Equatable {
    /// A dotted line under what Hunch would change; nothing changes until a guess is picked.
    case underline
    /// The word struck through with the fix after it; Tab applies it.
    case show
    /// Sure fixes go in as the word is finished; the ones it isn't sure about can get a dotted line.
    case fix

    /// Strong rereads whole sentences in the background: with "Show the fix" there is no place to show
    /// what it found.
    public var allowsStrong: Bool { self != .show }

    public var title: String {
        switch self {
        case .underline: "Underline it"
        case .show: "Show the fix"
        case .fix: "Fix it for me"
        }
    }

    public var summary: String {
        switch self {
        case .underline: "A dotted line marks what Hunch would change. Nothing changes until you click the word and pick a fix."
        case .show: "The word is struck through with the fix after it, and Tab applies it."
        case .fix: "Hunch fixes the word as soon as you finish it, and marks it with a solid line you can click to change it."
        }
    }
}

/// How far autocorrect goes: which kinds of fix it tries, and how sure it must be. A global setting
/// (Settings → Autocorrect) that apps, sites and categories can override.
public enum AutocorrectStrength: String, Codable, Sendable, CaseIterable, Equatable {
    /// Only fixes the system spell checker is sure of, one obvious fix per word ("teh" → "the").
    /// Never runs the language model: no model choices, no scoring, no load or prewarm.
    case light
    /// Today's behaviour (the default): the model chooses among likely fixes, scores real-word slips
    /// and confused words.
    case balanced
    /// Balanced, plus the whole-field rewrite: at pauses the model rereads the paragraph being typed and
    /// fixes the words it thinks are wrong (missing or doubled words and grammar slips too), keeping the
    /// writer's wording.
    case strong

    /// The strength that can take effect: with "Show the fix", Strong acts (and is shown) as Balanced
    /// (`AutocorrectAction.allowsStrong`).
    public static func allowed(_ strength: AutocorrectStrength, action: AutocorrectAction) -> AutocorrectStrength {
        !action.allowsStrong && strength == .strong ? .balanced : strength
    }

    /// The highest slider stop that may be picked.
    public static func maxIndex(action: AutocorrectAction) -> Int {
        allCases.firstIndex(of: action.allowsStrong ? .strong : .balanced) ?? allCases.count - 1
    }

    public var title: String {
        switch self {
        case .light: "Light"
        case .balanced: "Balanced"
        case .strong: "Strong"
        }
    }

    public var summary: String {
        switch self {
        case .light: "Only obvious spelling fixes the system spell checker is sure of. Never uses the model."
        case .balanced: "Spelling fixes, with the model choosing between likely words and catching slips that are real words."
        case .strong: "Everything in Balanced. When you pause, the model also rereads what you're writing and fixes missing words, doubled words and grammar slips, keeping your wording."
        }
    }
}

/// What autocorrect does right now, after the chosen strength and the power mode are combined.
public struct CorrectionMode: Sendable, Equatable {
    /// The strength in effect (efficiency power mode counts as `light`).
    public var strength: AutocorrectStrength
    /// Whether any autocorrect work may use the language model (scoring, choices, load, prewarm).
    public var usesModel: Bool { strength != .light }
    /// Whether the whole-field rewrite runs at pauses (Strong in power mode only).
    public var rewritesAtPauses: Bool { strength == .strong }

    public init(strength: AutocorrectStrength) { self.strength = strength }

    /// `chosen`: the app's strength (its own, else the general one). `efficiency`: Dynamic Power Mode
    /// is on and currently in Efficiency; autocorrect then acts like Light (spell checker only).
    /// This is the single place where a strength turns into behaviour: the finder's model-free mode and
    /// every model call in the coordinator follow `usesModel`, and the whole-field rewrite follows
    /// `rewritesAtPauses` (never in Light or Efficiency).
    public static func resolve(chosen: AutocorrectStrength, efficiency: Bool) -> CorrectionMode {
        if efficiency { return CorrectionMode(strength: .light) }
        return CorrectionMode(strength: chosen)
    }
}

/// How Backspace undoes an automatic fix at the caret ("Undo a fix with" in Autocorrect > Advanced).
public enum AutocorrectUndoGesture: String, Codable, Sendable, CaseIterable, Equatable {
    /// The first Backspace right after the fix brings the word back, with what followed it; the next
    /// one deletes.
    case backspace
    /// The first Backspace deletes as usual; a second within `autocorrectUndoDoubleTapMs` brings the
    /// word back.
    case doubleBackspace
}
