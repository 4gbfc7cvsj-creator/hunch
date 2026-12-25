import Foundation
import HunchCore

/// What an app's per-app choices come to when left at "Default": the base from the general
/// settings, then the built-in rule (seed), then the app's category, then the general switches that gate a per-app one
/// (screen context, learning, personal information only work when they are on in general too).
/// For the Settings UI labels ("Default (On)"); the resolver remains the source of truth at runtime.
public struct InheritedPolicy: Sendable, Equatable {
    public var suggestions: Bool
    /// Hunch is on for the place itself, whatever the general Suggestions switch says (macros follow this).
    public var hunchOn: Bool
    public var acceptWordKey: AcceptKey
    public var acceptFullKey: AcceptKey
    public var midLine: Bool
    public var screenContext: Bool
    public var learning: Bool
    public var personalInfo: Bool
    public var insertion: InsertionMode
    public var overlay: OverlayPreference
    public var autocorrect: Bool
    /// Autocorrect Strength here: the app's or category's own, else the general one.
    public var strength: AutocorrectStrength
    /// "When Hunch finds a mistake" here.
    public var mistakeAction: AutocorrectAction
    /// "Allow chat shorthand": on here and on in general.
    public var leavesChatShorthand: Bool
    /// "Auto-capitalization": on here and on in general (with general autocorrect).
    public var autoCapitalization: Bool
    public var appliesTextReplacements: Bool
    /// Fix punctuation: on here and on in general.
    public var fixesPunctuation: Bool
    /// "Fix commonly confused words": on here and on in general.
    public var fixConfusedWords: Bool
    /// "Fix quotes": the layer's value, else the general setting.
    public var fixesQuotes: Bool
    public var emoticonEmoji: Bool
    public var emojiSearch: Bool
    /// Inline macros: the layer's value, else Settings → Macros (off there turns them off everywhere).
    public var macros: Bool
    /// Each macro kind on or off from below, ending at Settings → Macros.
    public var macroKinds: [MacroKind: Bool]
    /// Each macro kind's trigger from below, ending at Settings → Macros.
    public var macroTriggers: [MacroKind: String]
    public var smartQuotes: Bool
    public var excludeSearchFields: Bool
    /// Suggested replies: on here and on in General.
    public var suggestedReplies: Bool
    public var shellCommandMode: ShellCommandMode
    public var writeShape: WriteShape
    public var writeCustomShapeID: UUID?
    public var customInstructions: String?
    public var tone: String?
    /// "Own look" from below; nil = Settings → Appearance.
    public var appearance: AppearanceSettings?
    /// Suggestion length and start point from below, ending at the general settings.
    public var length: LengthPreset
    public var dynamicLength: Bool
    public var minWordsBeforeSuggesting: Int

    /// `bundleID` nil: a category's own Default (the general settings only, no built-in rule).
    /// `category`: the settings of the category the app is in.
    /// `startsOff`: an app Hunch added under No category (`UncategorizedApps.off` on top of the rule).
    public init(bundleID: String?, settings: HunchSettings, seeds: [PolicyKey: AppPolicyPatch] = Seeds.table,
                category: AppPolicyPatch? = nil, startsOff: Bool = false) {
        var p = AppPolicy(enabled: settings.completionsEnabledByDefault, midLineEnabled: settings.midLineByDefault,
                          autocorrectEnabled: settings.autocorrectEnabled, autocorrectStrength: settings.autocorrectStrength,
                          autocorrectAction: settings.autocorrectBaseAction,
                          emoticonEmojiEnabled: settings.emoji.enabled, emojiSearchEnabled: settings.emoji.enabled)
        if let bundleID, let seed = seeds[.app(bundleID: bundleID)] { p = p.applying(seed) }
        if let category { p = p.applying(category.behavior) }
        if startsOff { p = p.applying(UncategorizedApps.off) }
        customInstructions = p.customInstructions
        tone = p.tone
        appearance = p.appearance
        length = p.length ?? settings.length
        dynamicLength = p.dynamicLength ?? settings.dynamicLength
        minWordsBeforeSuggesting = p.minWordsBeforeSuggesting ?? settings.minWordsBeforeSuggesting
        // The general Suggestions switch is the hard gate: off there, no app gets suggestions.
        suggestions = settings.enabled && p.enabled
        hunchOn = p.enabled
        acceptWordKey = p.acceptWordKey
        acceptFullKey = p.acceptFullKey
        midLine = p.midLineEnabled
        screenContext = settings.screenContextEnabled && p.screenContextAllowed
        learning = settings.learning.enabled && p.learningAllowed
        personalInfo = settings.usePersonalInfo && p.personalInfoAllowed
        insertion = p.insertion
        overlay = p.overlay
        autocorrect = p.autocorrectEnabled
        strength = p.autocorrectStrength
        mistakeAction = p.mistakeAction
        leavesChatShorthand = settings.autocorrectLeaveChatShorthand && p.leavesChatShorthand
        autoCapitalization = settings.autocorrectEnabled && settings.autocorrectCapitalization
            && p.autoCapitalizationAllowed
        appliesTextReplacements = p.appliesTextReplacements
        fixesPunctuation = settings.fixPunctuation && p.fixesPunctuation
        fixConfusedWords = settings.autocorrectFixConfusedWords && p.fixConfusedWordsAllowed
        fixesQuotes = p.fixesQuotes ?? settings.autocorrectFixQuotes
        emoticonEmoji = p.emoticonEmojiEnabled
        emojiSearch = p.emojiSearchEnabled
        macros = settings.macros.enabled && (p.macrosEnabled ?? true)
        var kinds: [MacroKind: Bool] = [:]
        var triggers: [MacroKind: String] = [:]
        for kind in MacroKind.allCases {
            kinds[kind] = p.macroKinds?[kind.rawValue] ?? settings.macros.isOn(kind)
            triggers[kind] = p.macroTriggers?[kind.rawValue].flatMap { MacroSettings.isUsableTrigger($0) ? $0 : nil }
                ?? settings.macros.trigger(for: kind)
        }
        macroKinds = kinds
        macroTriggers = triggers
        smartQuotes = p.smartQuotesEnabled
        excludeSearchFields = p.excludeSearchFields
        suggestedReplies = settings.suggestedRepliesEnabled && p.suggestedRepliesAllowed
        shellCommandMode = p.shellCommandMode
        writeShape = p.writeShape
        writeCustomShapeID = p.writeCustomShapeID
    }
}
