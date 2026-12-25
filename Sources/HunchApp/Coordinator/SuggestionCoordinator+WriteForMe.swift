import AppKit
import Carbon.HIToolbox
import CoreText
import Foundation
import HunchCore
import HunchInput
import HunchMacros
import HunchGIF
import HunchEmoji
import HunchEngine
import HunchFocus
import HunchPrompt
import HunchHistory
import HunchOverlay
import HunchPolicy
import HunchScreen
import HunchSession
import HunchShell
import HunchText

/// Write for me and dictation: what they read from the coordinator (the field, its policy, tone and
/// privacy).
extension SuggestionCoordinator {
    // MARK: Write for me

    /// Asks the focus tracker for a read now (the next context arrives through `handle`).
    func requestContextNow() { requestFreshContext() }

    /// Asks for a read now that arrives even when the field is unchanged since the last one: for a
    /// caller waiting on a read taken after some moment (dictation's insert).
    func requestFreshReadNow() {
        keylessText.noteOwnInsert()  // dictation's text may be in without a read while it held the field
        requestForcedContext()
    }

    /// The newest suggestion request id: a write on the shared model runs as this id, so it is the
    /// newest job there until the user types again.
    var currentRequestID: RequestID { session.newestRequestID }

    /// The writer, the place and the reference text for a write-for-me draft, built like a
    /// suggestion's prompt input. `before`/`after` are the field's text around the range.
    func writeInput(context: TextContext, textBefore: String, textAfter: String) async -> PromptInput {
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        let settings = settings()
        let instructions = settings.customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = screen?.excerptText(for: context.field, policy: policy)
        let tone = threadToneReading(for: context, screen: excerpt)
        var input = PromptInput(
            before: textBefore, after: textAfter,
            surface: policy.omitSurfaceContext ? .unknown : context.metadata.surface,
            globalInstructions: instructions.isEmpty ? nil : instructions,
            appInstructions: SuggestionRequestBuilder.placeInstructions(
                policy: policy, threadTone: tone.reading.tone,
                officialForm: officialForm(for: context, screen: excerpt).isOfficial, styled: false),
            aboutWriter: settings.usePersonalInfo && policy.personalInfoAllowed
                ? Self.aboutWriter(aboutMe: settings.aboutMe) : nil,
            preferredLanguages: InputMethodState.shared.promptLanguages,
            maxWords: 0, allowNewlines: true,
            screenContext: excerpt,
            clipboard: clipboard?.excerpt(for: context, policy: policy),
            appName: context.app.localizedName,
            domain: context.urlHost,
            windowTitle: settings.windowTitleContextEnabled ? context.windowTitle : nil,
            allowedScripts: InputSourceScripts.shared.allowed,
            preferredHanScript: InputSourceScripts.shared.preferredHan,
            fieldLabel: context.metadata.label ?? context.metadata.placeholder,
            quoteStyle: policy.smartQuotesEnabled ? .matchField : .straight)
        // For telling my messages from theirs in name-labeled chats (never put into the prompt by itself).
        input.writerName = NSFullUserName()
        input.toneDiagnostic = toneDiagnostic(tone, context: context, policy: policy, style: nil)
        if let learning {
            let appKey = AppKey.make(bundleID: context.app.bundleID, urlHost: context.urlHost)
            let allowed = CodeSurfaceRules.learningAllowed(policy: policy, surface: context.metadata.surface)
            input.styleExamples = await learning.styleExamples(for: textBefore, field: context.field, appKey: appKey,
                                                               learningAllowed: allowed)
        }
        return input
    }

    /// Dictation's view of the field it starts in: the app's settings, and the screen text near it
    /// (nil unless screen awareness is on and allowed there).
    /// What dictation may do in the app in front: from the field's policy, or with no readable field,
    /// from why focus was blocked and the frontmost app's policy.
    /// The focus engine's latest word on the app in front, for the clipboard's source check.
    func clipboardFocus(frontmost: String?) -> ClipboardSource.Focus? {
        if let context = latestContext?.context {
            // A read with suggestions off (autocorrect only) is not a read for the clipboard's sake.
            if !settings().enabled { return ClipboardSource.Focus(bundleID: context.app.bundleID, blockReason: .globallyDisabled) }
            return ClipboardSource.Focus(bundleID: context.app.bundleID, urlHost: context.urlHost)
        }
        // Secure Input can block before the app is known: it's the one in front.
        guard let block = latestBlock, let bundleID = block.app?.bundleID ?? frontmost else { return nil }
        return ClipboardSource.Focus(bundleID: bundleID, blockReason: block.reason)
    }

    /// Focus is on something dictation can type into: a read field, or one blocked for another
    /// reason than not being editable (an app Hunch is off in, a selection, marked text…).
    var focusIsOnTextField: Bool {
        if latestContext != nil { return true }
        guard let block = latestBlock else { return false }
        return block.reason != .notEditable
    }

    func dictationPrivacy(frontmostBundleID: String?) -> DictationPrivacy {
        if let context = latestContext?.context {
            return DictationPrivacy.decide(policy: policy(bundleID: context.app.bundleID, urlHost: context.urlHost),
                                           blockReason: settings().enabled ? nil : .globallyDisabled)
        }
        let bundleID = latestBlock?.app?.bundleID ?? frontmostBundleID
        let appPolicy = bundleID.map { policy(bundleID: $0, urlHost: nil) } ?? .default
        return DictationPrivacy.decide(policy: appPolicy, blockReason: latestBlock?.reason)
    }

    /// The app's settings for dictation that started with no readable field (by bundle ID only).
    func dictationPolicy(bundleID: String) -> AppPolicy {
        policy(bundleID: bundleID, urlHost: nil)
    }

    func dictationReference(context: TextContext) -> (policy: AppPolicy, screen: String?) {
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        return (policy, screen?.excerptText(for: context.field, policy: policy))
    }

    /// For dictation in a chat: the conversation's tone (as suggestions read it) and the style picked
    /// for the field, which decide whether dictation writes the user's chat style and shorthand.
    /// `screen`: the excerpt `dictationReference` gave.
    func dictationTone(context: TextContext, screen: String?) -> (tone: ThreadTone?, styleID: String?) {
        (threadToneReading(for: context, screen: screen).reading.tone, style(for: context)?.id)
    }

    /// Whether "Use my chat shorthand" is on and learning is allowed in this place.
    func dictationUsesShorthand(policy: AppPolicy, context: TextContext) -> Bool {
        settings().suggestionsUseChatShorthand && settings().learning.enabled
            && CodeSurfaceRules.learningAllowed(policy: policy, surface: context.metadata.surface)
    }
}
