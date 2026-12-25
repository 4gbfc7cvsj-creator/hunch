// The suggestion request as the app sends it, shared by the app (`SuggestionCoordinator.makeRequest`) and
// the eval (`hunch-eval replay`, the real-world suite and bake-offs), so the eval can't drift from what the
// app sends. Everything that comes from live app state (the screen cache, the clipboard, the keyboard, the
// account name, the style in use) is passed in; the rules for turning settings and the app's policy into a
// prompt input and decode settings live here.
//
// Not here: what's added after the request is built, from the writer's history (learned-word bias, writing
// samples, vocabulary notes). The eval adds its own stand-ins for those.
import Foundation

/// What the app reads from its live state for one request.
public struct RequestEnvironment: Sendable {
    /// The field's latest cached screen excerpt (a request never waits for OCR), nil when none.
    public var screenContext: String?
    /// Interface lines dropped from that excerpt (diagnostics).
    public var screenInterfaceDropped: Int
    /// That excerpt was read through Accessibility (diagnostics).
    public var screenReadByAccessibility = false
    /// The clipboard excerpt the app's clipboard rules allow here.
    public var clipboard: String?
    /// The writer's languages for the prompt (keyboard and system languages).
    public var preferredLanguages: [String]
    /// Scripts the writer's keyboards type; nil = no limit.
    public var allowedScripts: Set<String>?
    public var preferredHanScript: HanVariant?
    /// The macOS account's full and short names ("Name: …" in About me when they differ).
    public var fullUserName: String?
    public var loginName: String?
    /// The suggestion style in use for this field, if any.
    public var style: SuggestionStyle?
    /// The tone of the conversation on screen (`ThreadTone`, read once per conversation), nil when there's
    /// no thread or no clear tone.
    public var threadTone: ThreadTone?
    /// The field is part of an official form (`OfficialForm`).
    public var officialForm = false
    /// Characters that fit from the caret to the right edge of the caret line (dynamic length's room),
    /// nil when the caret's place isn't known.
    public var roomCharacters: Int?

    public init(screenContext: String? = nil, screenInterfaceDropped: Int = 0, clipboard: String? = nil,
                preferredLanguages: [String] = [], allowedScripts: Set<String>? = nil,
                preferredHanScript: HanVariant? = nil, fullUserName: String? = nil, loginName: String? = nil,
                style: SuggestionStyle? = nil, roomCharacters: Int? = nil, threadTone: ThreadTone? = nil) {
        self.roomCharacters = roomCharacters
        self.threadTone = threadTone
        self.screenContext = screenContext
        self.screenInterfaceDropped = screenInterfaceDropped
        self.clipboard = clipboard
        self.preferredLanguages = preferredLanguages
        self.allowedScripts = allowedScripts
        self.preferredHanScript = preferredHanScript
        self.fullUserName = fullUserName
        self.loginName = loginName
        self.style = style
    }
}

public enum SuggestionRequestBuilder {
    /// Who the writer is: "Name: …" from the account's full name (skipped when it is empty or just the
    /// short login name), then the "About me" text. Nil when both are empty.
    public static func aboutWriter(aboutMe: String, fullName: String?, loginName: String?) -> String? {
        let full = (fullName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = !full.isEmpty && full != loginName ? "Name: \(full)." : nil
        let about = aboutMe.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [name, about.isEmpty ? nil : about].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The tone note for this request: the conversation's own tone when one is on screen, else the app's,
    /// site's or category's tone, else the note for an official form. Nil when none says anything (a picked
    /// style replaces them all).
    public static func toneNote(policy: AppPolicy, threadTone: ThreadTone?, officialForm: Bool = false) -> String? {
        if let threadTone { return threadTone.instruction }
        let tone = (policy.tone ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if tone.isEmpty { return officialForm ? OfficialForm.instruction : nil }
        return tone
    }

    /// The app/site slot of the prompt: the tone note (unless a style is picked), then the place's notes,
    /// which only ever add.
    public static func placeInstructions(policy: AppPolicy, threadTone: ThreadTone?, officialForm: Bool = false,
                                         styled: Bool) -> String? {
        let tone = styled ? nil : toneNote(policy: policy, threadTone: threadTone, officialForm: officialForm)
        let notes = (policy.customInstructions ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [tone, notes.isEmpty ? nil : notes].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Whether the model's confidence sets the length here: the app's or site's own choice, else General.
    public static func usesDynamicLength(policy: AppPolicy, settings: HunchSettings) -> Bool {
        policy.dynamicLength ?? settings.dynamicLength
    }

    /// The completion request for `context` under `policy` and `settings` (not for shell prompts, which
    /// the app builds on its own).
    public static func make(id: RequestID, context: TextContext, policy: AppPolicy, settings: HunchSettings,
                            environment env: RequestEnvironment) -> CompletionRequest {
        // A suggestion style replaces the tone only (About me, writing habits and the place's notes stay) and
        // may set the length.
        let style = env.style
        var policy = policy
        if let length = style?.length { policy.length = length }
        let preset = policy.length ?? settings.length
        var decode = settings.decode
        // The older word limit only applies where no length is chosen here.
        decode.maxWords = policy.length == nil ? (policy.maxWordsOverride ?? preset.maxWords) : preset.maxWords
        decode.minWords = min(preset.minWords, decode.maxWords)
        decode.maxTokens = max(decode.maxTokens, preset.maxTokens)
        decode.holdEndBelowMinWords = preset.holdsEnd
        decode.allowNewline = false
        decode.wordStartMinFirstLogProb = settings.suggestionConfidence.wordStartMinFirstLogProb
        // "Start suggesting after: Auto": a stricter floor for the first words of a line.
        if (policy.minWordsBeforeSuggesting ?? settings.minWordsBeforeSuggesting) == HunchSettings.autoStartWords {
            EarlyLineFloor.apply(before: context.before, surface: context.metadata.surface,
                                 tuning: settings.earlyLineTuning, to: &decode)
        }
        // Dynamic length (here or in General) replaces the length, a style's included.
        if usesDynamicLength(policy: policy, settings: settings) {
            DynamicLength.apply(roomCharacters: env.roomCharacters, to: &decode)
        }
        let instructions = settings.customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        var input = PromptInput(
            before: context.before, after: context.after,
            surface: policy.omitSurfaceContext ? .unknown : context.metadata.surface,
            // Writing habits (About me) always go; nothing replaces them.
            globalInstructions: instructions.isEmpty ? nil : instructions,
            appInstructions: placeInstructions(policy: policy, threadTone: env.threadTone,
                                               officialForm: env.officialForm, styled: style != nil),
            aboutWriter: settings.usePersonalInfo && policy.personalInfoAllowed
                ? aboutWriter(aboutMe: settings.aboutMe, fullName: env.fullUserName, loginName: env.loginName) : nil,
            preferredLanguages: env.preferredLanguages,
            maxWords: decode.maxWords, allowNewlines: false,
            screenContext: env.screenContext,
            clipboard: env.clipboard,
            // Where the user is writing: app name and site always (metadata), the window title only
            // when opted in (it can carry chat names or email subjects).
            appName: context.app.localizedName,
            domain: context.urlHost,
            windowTitle: settings.windowTitleContextEnabled ? context.windowTitle : nil,
            allowedScripts: env.allowedScripts,
            preferredHanScript: env.preferredHanScript,
            // The field's label, else its placeholder: what belongs in this box. A code buffer's
            // label is the editor's accessibility hint, not a description of the text.
            fieldLabel: context.metadata.surface == .code ? nil : context.metadata.label ?? context.metadata.placeholder,
            quoteStyle: policy.smartQuotesEnabled ? .matchField : .straight)
        if let style { input.styleInstructions = style.instructions }
        // Where the note for an official form goes, the text is also called a form entry (measured together).
        if style == nil, env.officialForm, !policy.omitSurfaceContext,
           toneNote(policy: policy, threadTone: env.threadTone, officialForm: true) == OfficialForm.instruction {
            input.surface = .form
        }
        input.writerName = env.fullUserName
        input.threadToneNote = style == nil ? env.threadTone?.instruction : nil
        let screenRange = HunchSettings.screenContextTokenRange
        input.screenTokenLimit = min(max(settings.screenContextTokenLimit, screenRange.lowerBound), screenRange.upperBound)
        input.screenInterfaceDropped = env.screenInterfaceDropped
        input.screenReadByAccessibility = env.screenReadByAccessibility
        return CompletionRequest(id: id, context: context, input: input, decode: decode)
    }
}
