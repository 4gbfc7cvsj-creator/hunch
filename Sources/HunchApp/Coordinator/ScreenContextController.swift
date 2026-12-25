import CoreGraphics
import Foundation
import HunchCore
import HunchPolicy
import HunchScreen
import HunchText

/// Opt-in screen context (track S) for the focused field. Fetches an excerpt when a field gains
/// focus and after typing pauses for `ScreenContextDecision.typingPause`, always with a FRESH gate
/// pass from the focus tracker. Requests never wait for OCR: they take the latest cached excerpt
/// for their field. Only one excerpt (for the current field) is held; it is dropped on focus loss.
@MainActor
final class ScreenContextController {
    /// Enough for the whole field column of a large window; the framer's token budget decides how
    /// much of it (newest lines, just above the field, first) actually reaches the prompt.
    static let maxCharacters = 16_000

    private let provider: ScreenContextProvider
    private let freshPass: @Sendable (FieldID) async -> SecureGatePass?
    private let settings: () -> HunchSettings

    private var context: TextContext?
    private var geometry: CaretGeometry?
    private var policy = AppPolicy.default
    private var cache: (field: FieldID, excerpt: ScreenExcerpt)?
    private var lastActivity = ContinuousClock.now
    private var pauseTask: Task<Void, Never>?
    private var fetchTask: Task<Void, Never>?
    private var fetchGeneration: UInt64 = 0
    /// Eval only (`AXChatScreen.dualRead`): the screenshot read of the same moment as an
    /// Accessibility read.
    /// Kept only while it is of the same read as the cached excerpt (`capturedAt`).
    private var alternate: (field: FieldID, capturedAt: ContinuousClock.Instant, text: String)?
    /// The last Accessibility read of a box that just lost focus: Electron apps take focus off the box
    /// and give it straight back, and requests in between should keep the conversation.
    private var lostAX: (field: FieldID, excerpt: ScreenExcerpt, lastTheirs: String?, at: ContinuousClock.Instant)?
    static let focusBounce: Duration = .seconds(3)
    /// The app reported a change while a read was running.
    private var pendingChange = false
    /// The system dictionary's verdict on a lowercase word, for `ScreenWords` (set by the app).
    var isMisspelled: (@Sendable (String) -> Bool)?
    /// Distinctive words of the cached excerpt, built once per excerpt (never per key press).
    private var wordsCache: (signature: UInt64, capturedAt: ContinuousClock.Instant, words: ScreenWords)?
    /// The senders named in the last Accessibility read of a field's conversation, for autocorrect to
    /// leave alone (`screenWords`).
    private var axSenders: (field: FieldID, names: [String])?
    /// The writer's sent messages per app, in memory only: speaker evidence for chat screens.
    private var sent = SentMessages()
    /// A message was just sent from `context`'s box: its text and the screen text it answered (the
    /// latest usable read of that box, from before it was sent), for learned replies.
    var onSent: (@MainActor (_ text: String, _ context: TextContext, _ screen: String?) -> Void)?

    /// Reads the conversation through Accessibility in apps that share it well (`AXChatScreen`).
    private let axReader = ScreenAXReader()
    /// The newest message from someone else in the last Accessibility read, to spot a new one.
    private var lastTheirs: String?
    /// A new message from someone else that was still changing at the last read (a reply being
    /// written), and the read that checks whether it has stopped.
    private var theirsCandidate: String?
    private var settleTask: Task<Void, Never>?
    static let replySettle: Duration = .milliseconds(1200)
    /// Someone else's new message arrived in the conversation being typed in (read through
    /// Accessibility): a new suggestion may fit better.
    var onConversationChanged: (@MainActor () -> Void)?

    /// The writer's avatars in list chats (Discord), learned from their sent messages, saved.
    private let myAvatars: MyAvatarStore
    /// Interface lines learned per app (crunch job 28, `PromptCacheSwitches.learnedFooters`), saved.
    private let footers: LearnedFooterStore?

    init(provider: ScreenContextProvider, freshPass: @escaping @Sendable (FieldID) async -> SecureGatePass?,
         settings: @escaping () -> HunchSettings, myAvatars: MyAvatarStore, footers: LearnedFooterStore? = nil) {
        self.myAvatars = myAvatars
        self.footers = footers
        self.provider = provider
        self.freshPass = freshPass
        self.settings = settings
        axReader.onChange = { [weak self] in self?.fetch(.conversationChanged) }
    }

    /// The Accessibility reader for `context`'s app, nil when it is read from a screenshot.
    private static func axKind(_ context: TextContext) -> AXChatScreen.Kind? {
        AXChatScreen.kind(bundleID: context.app.bundleID, urlHost: context.urlHost)
    }

    /// Sent messages are kept per app, and per site in a browser.
    static func sentKey(_ context: TextContext) -> String {
        context.app.bundleID + (context.urlHost.map { "|" + $0 } ?? "")
    }

    /// The app's sent messages (for a fresh screen read elsewhere, such as suggested replies).
    func sentMessages(for context: TextContext) -> [String] { sent.messages(app: Self.sentKey(context)) }

    /// The global Screen switch (an app's own On still works with it off: `AppPolicy.screenContextOn`).
    private var globallyEnabled: Bool { settings().screenContextEnabled }

    /// Screen context in effect for the current field's app (the general switch, the Screen switch
    /// and the app's own setting).
    private var inEffect: Bool { settings().enabled && policy.screenContextOn(globally: globallyEnabled) }

    /// `policy` with the general Suggestions switch as the hard gate: off there, no app counts as on.
    private func gated(_ policy: AppPolicy) -> AppPolicy {
        guard !settings().enabled else { return policy }
        var p = policy
        p.enabled = false
        return p
    }

    // MARK: Inputs (from the suggestion coordinator)

    /// A gated context arrived (focus or a change in the same field).
    func noteContext(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) {
        let isNewField = self.context?.field != context.field
        if let message = sent.note(app: Self.sentKey(context), field: context.field,
                                   text: context.looksEmpty ? "" : context.before + context.after) {
            onSent?(message, context, excerptText(for: context.field, policy: policy))
        }
        self.context = context
        self.geometry = geometry
        self.policy = policy
        guard inEffect else { return clear() }
        let axKind = Self.axKind(context)
        // Chats are read again when the app says they changed; pages and Mail only as a screenshot would be
        // (focus, a pause in typing): a page's changes are rarely a message to answer.
        let watches = axKind.map { AXChatScreen.watchesChanges($0, bundleID: context.app.bundleID) } ?? false
        if isNewField {
            axReader.watch(pid: watches ? context.field.pid : nil)
            // Focus came back to the same box (Electron apps bounce focus often, with or without a
            // moment of no focus): a conversation read through Accessibility still holds until the
            // fresh read below lands, so requests in between keep it.
            let lost = lostAX.flatMap { ContinuousClock.now - $0.at <= Self.focusBounce ? $0 : nil }
            let previous = cache.map { (field: $0.field, excerpt: $0.excerpt, lastTheirs: lastTheirs) }
                ?? lost.map { (field: $0.field, excerpt: $0.excerpt, lastTheirs: $0.lastTheirs) }
            lostAX = nil
            if axKind != nil, let previous, previous.excerpt.readByAccessibility,
               previous.field.pid == context.field.pid, previous.field.elementHash == context.field.elementHash {
                cache = (context.field, previous.excerpt)
                lastTheirs = previous.lastTheirs
                if let alt = alternate, alt.field == previous.field { alternate = (context.field, alt.capturedAt, alt.text) }
            } else {
                lastTheirs = nil
                cache = nil
                alternate = nil
            }
            theirsCandidate = nil
            wordsCache = nil
            fetchTask?.cancel()
            fetchTask = nil
            fetch(.fieldFocused)
        } else if watches, axReader.watchedPID != context.field.pid {
            // Back on after a pause or the switch (`clear` stopped watching): watch and read again.
            axReader.watch(pid: context.field.pid)
            fetch(.fieldFocused)
        } else {
            schedulePauseCheck()
        }
    }

    func noteTyping() {
        lastActivity = .now
        if context != nil { schedulePauseCheck() }
    }

    /// Focus lost or blocked: forget the field and its excerpt.
    func focusEnded() {
        sent.focusEnded()
        let kept = cache.flatMap { $0.excerpt.readByAccessibility
            ? (field: $0.field, excerpt: $0.excerpt, lastTheirs: lastTheirs, at: ContinuousClock.now) : nil }
        context = nil
        geometry = nil
        clear()
        lostAX = kept
    }

    /// Feature turned off: drop everything.
    func clear() {
        alternate = nil
        lostAX = nil
        theirsCandidate = nil
        settleTask?.cancel()
        settleTask = nil
        axReader.watch(pid: nil)
        lastTheirs = nil
        cache = nil
        wordsCache = nil
        axSenders = nil
        pauseTask?.cancel()
        pauseTask = nil
        fetchTask?.cancel()
        fetchTask = nil
        let provider = self.provider
        Task { await provider.purge() }
    }

    /// Interface lines left out of the latest usable excerpt for `field` (diagnostics).
    func excerptInterfaceDropped(for field: FieldID, policy: AppPolicy) -> Int {
        ScreenContextDecision.usableExcerpt(cachedField: cache?.field, excerpt: cache?.excerpt, field: field,
                                            globallyEnabled: globallyEnabled, policy: gated(policy))?.interfaceDropped ?? 0
    }

    /// The latest usable excerpt text for `field`, or nil. Never waits.
    func excerptText(for field: FieldID, policy: AppPolicy) -> String? {
        ScreenContextDecision.usableExcerpt(cachedField: cache?.field, excerpt: cache?.excerpt, field: field,
                                            globallyEnabled: globallyEnabled, policy: gated(policy))?.text
    }

    /// How old the usable excerpt for `field` is, or nil when there is none (diagnostics, perf.log).
    func excerptAge(for field: FieldID, policy: AppPolicy) -> Duration? {
        guard let excerpt = cache?.excerpt, ScreenContextDecision.usableExcerpt(
            cachedField: cache?.field, excerpt: excerpt, field: field, globallyEnabled: globallyEnabled,
            policy: gated(policy)) != nil else { return nil }
        return ContinuousClock.now - excerpt.capturedAt
    }

    /// Suggested replies: the excerpt for `field` when it is at most `maxAge` old, else a fresh one
    /// fetched now (waiting at most `timeout`). Nil under the same gates as `excerptText`.
    func freshExcerptText(for field: FieldID, policy: AppPolicy, maxAge: Duration,
                          timeout: Duration) async -> String? {
        await freshExcerpt(for: field, policy: policy, maxAge: maxAge, timeout: timeout)?.text
    }

    /// A screen read for suggested replies and how it was got, for the diagnostic console.
    struct FreshRead {
        var text: String
        /// Read now (false: the cached read was recent enough).
        var fetched: Bool
        /// How old the read was when handed over.
        var age: Duration
        /// Time spent waiting for it.
        var waited: Duration
        /// Speaker evidence from sent messages: remembered for this app, blocks they confirmed as
        /// "Me", and blocks whose "Me" label they took away (nil when unknown, as for a re-ask).
        var sent: (remembered: Int, confirmed: Int, vetoed: Int)? = nil
    }

    /// `freshExcerptText` with how the read was got.
    func freshExcerpt(for field: FieldID, policy: AppPolicy, maxAge: Duration, timeout: Duration) async -> FreshRead? {
        let started = ContinuousClock.now
        func read(fetched: Bool) -> FreshRead? {
            guard let cache, let text = excerptText(for: field, policy: policy) else { return nil }
            let now = ContinuousClock.now
            let remembered = context.map { sent.messages(app: Self.sentKey($0)).count } ?? 0
            return FreshRead(text: text, fetched: fetched, age: now - cache.excerpt.capturedAt, waited: now - started,
                             sent: (remembered, cache.excerpt.sentConfirmed, cache.excerpt.sentVetoed))
        }
        if let cache, cache.field == field, ContinuousClock.now - cache.excerpt.capturedAt <= maxAge {
            return read(fetched: false)
        }
        if fetchTask == nil, context?.field == field { fetch(.fieldFocused) }
        let deadline = ContinuousClock.now + timeout
        while fetchTask != nil, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard let cache, cache.field == field, ContinuousClock.now - cache.excerpt.capturedAt <= maxAge + timeout
        else { return nil }
        return read(fetched: true)
    }

    /// The distinctive words on screen for `field`, empty unless the same gates as `excerptText` hold
    /// (global switch, the app's "Allow screen context", fresh excerpt). Cached per excerpt.
    /// `windowTitle`: the window's title when titles are allowed as context (its names count whatever
    /// the screen gates say). Senders of the messages read through Accessibility count with the excerpt.
    func screenWords(for field: FieldID, policy: AppPolicy, windowTitle: String? = nil) -> ScreenWords {
        guard let isMisspelled else { return .empty }
        let title = windowTitle.map { ScreenWords(names: [$0], isTitle: true, isMisspelled: isMisspelled) } ?? .empty
        guard let excerpt = ScreenContextDecision.usableExcerpt(
                  cachedField: cache?.field, excerpt: cache?.excerpt, field: field,
                  globallyEnabled: globallyEnabled, policy: gated(policy))
        else { return title }
        let senders = axSenders.flatMap { $0.field == field ? $0.names : nil } ?? []
        let named = title.merging(senders.isEmpty ? .empty : ScreenWords(names: senders, isMisspelled: isMisspelled))
        if let c = wordsCache, c.signature == excerpt.signature, c.capturedAt == excerpt.capturedAt {
            return c.words.merging(named)
        }
        let words = ScreenWords(text: excerpt.text, isMisspelled: isMisspelled)
        wordsCache = (excerpt.signature, excerpt.capturedAt, words)
        return words.merging(named)
    }

    // MARK: Fetching

    private func schedulePauseCheck() {
        lastActivity = .now
        pauseTask?.cancel()
        pauseTask = Task { [weak self] in
            try? await Task.sleep(for: ScreenContextDecision.typingPause)
            guard !Task.isCancelled, let self else { return }
            self.fetch(.typingPaused(ContinuousClock.now - self.lastActivity))
        }
    }

    private func fetch(_ trigger: ScreenContextDecision.Trigger) {
        guard let context else { return }
        let axKind = Self.axKind(context)
        // A change signal while a read is running: read again once it is done.
        if fetchTask != nil, trigger == .conversationChanged { pendingChange = true }
        guard fetchTask == nil, let geometry,
              ScreenContextDecision.shouldFetch(globallyEnabled: globallyEnabled, policy: gated(policy),
                                                permitted: axKind != nil || provider.isPermitted(), trigger: trigger)
        else { return }
        let field = context.field
        let provider = self.provider
        let freshPass = self.freshPass
        let sentMessages = sent.messages(app: Self.sentKey(context))
        let listChat = ChatSides.isListChat(bundleID: context.app.bundleID, urlHost: context.urlHost)
        let avatarKey = Self.sentKey(context)
        let mine = listChat ? myAvatars.avatars(app: avatarKey) : []
        let footerUnits = footers?.units(app: avatarKey) ?? []
        let chat = LearnedFooters.chatKey(windowTitle: context.windowTitle,
                                          appName: context.app.localizedName, day: Date())
        fetchGeneration &+= 1
        let generation = fetchGeneration
        let senderNames = ChatSides.hasSenderNames(surface: context.metadata.surface, bundleID: context.app.bundleID,
                                                   urlHost: context.urlHost)
        fetchTask = Task { [weak self] in
            defer {
                if self?.fetchGeneration == generation {
                    self?.fetchTask = nil
                    if self?.pendingChange == true {
                        self?.pendingChange = false
                        self?.fetch(.conversationChanged)
                    }
                }
            }
            // A pass minted just now on the AX thread for the still-focused field; nil → no capture.
            guard let pass = await freshPass(field), !Task.isCancelled else { return }
            if let axKind, let self {
                switch await self.readAX(axKind, context: context, sentMessages: sentMessages,
                                         senderNames: senderNames) {
                case .read(let excerpt, let newMessage):
                    guard !Task.isCancelled, self.context?.field == field, self.inEffect else { return }
                    self.cache = excerpt.map { (field, $0) }
                    self.alternate = nil
                    // After the cache holds the new message, so the request it starts sees it.
                    if newMessage { self.onConversationChanged?() }
                    guard let excerpt, AXChatScreen.dualRead, provider.isPermitted() else { return }
                    // Eval only: the same moment from a screenshot, for eval captures.
                    let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
                    let flip = { (r: CGRect) in
                        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
                    }
                    let ocr = await provider.excerpt(
                        app: context.app, fieldFrame: geometry.fieldFrame.map(flip),
                        caretRect: flip(geometry.caretRect), pass: pass, maxCharacters: Self.maxCharacters,
                        fieldBefore: context.before, fieldAfter: context.after,
                        chatSides: ChatSides.applies(surface: context.metadata.surface,
                                                     bundleID: context.app.bundleID, urlHost: context.urlHost),
                        bubbleApp: ChatSides.isBubbleApp(bundleID: context.app.bundleID, urlHost: context.urlHost),
                        sentMessages: sentMessages, senderNames: senderNames,
                        listChat: listChat, myAvatars: mine, learnedFooters: footerUnits)
                    if self.context?.field == field, self.cache?.excerpt.capturedAt == excerpt.capturedAt {
                        self.alternate = ocr.map { (field, excerpt.capturedAt, $0.text) }
                    }
                    return
                case .unreadable:
                    // Not found this time (a window still loading): a screenshot, if allowed.
                    guard provider.isPermitted() else { return }
                }
            }
            // Geometry arrives in AppKit coordinates; capture and OCR work in the global top-left
            // space that ScreenCaptureKit uses.
            let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
            let flip = { (r: CGRect) in CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height) }
            let excerpt = await provider.excerpt(
                app: context.app, fieldFrame: geometry.fieldFrame.map(flip), caretRect: flip(geometry.caretRect),
                pass: pass,
                maxCharacters: Self.maxCharacters, fieldBefore: context.before, fieldAfter: context.after,
                chatSides: ChatSides.applies(surface: context.metadata.surface, bundleID: context.app.bundleID,
                                               urlHost: context.urlHost),
                bubbleApp: ChatSides.isBubbleApp(bundleID: context.app.bundleID, urlHost: context.urlHost),
                sentMessages: sentMessages,
                senderNames: ChatSides.hasSenderNames(surface: context.metadata.surface, bundleID: context.app.bundleID,
                                                      urlHost: context.urlHost),
                listChat: listChat, myAvatars: mine, learnedFooters: footerUnits)
            guard let self else { return }
            // Footers are counted only with Learn from my writing on, like the rest of Learned data.
            if let footers = self.footers, let zone = excerpt?.footerZone, self.settings().learning.enabled {
                footers.observe(zone: zone, app: avatarKey, chat: chat)
            }
            // Like the rest of Learned data, new avatars are saved only with Learn from my writing on.
            if let learned = excerpt?.learnedAvatars, !learned.isEmpty, self.settings().learning.enabled {
                self.myAvatars.learn(learned, app: avatarKey)
            }
            guard !Task.isCancelled, self.context?.field == field, self.inEffect else { return }
            if let excerpt { self.cache = (field, excerpt) }
        }
    }

    // MARK: Accessibility

    private enum AXRead {
        /// The conversation was found; nil when it holds nothing to use. `newMessage`: someone else's
        /// newest message is new since the last read (and done changing).
        case read(ScreenExcerpt?, newMessage: Bool)
        case unreadable
    }

    /// Reads the conversation of `context`'s window through Accessibility. Says when someone else's
    /// newest message changed since the last read (`onConversationChanged`).
    private func readAX(_ kind: AXChatScreen.Kind, context: TextContext, sentMessages: [String],
                        senderNames: Bool) async -> AXRead {
        let started = ContinuousClock.now
        guard let root = await axReader.read(pid: context.field.pid, fieldHash: context.field.elementHash),
              let lines = AXChatScreen.lines(kind, root: root, sent: sentMessages) else {
            SuggestionCoordinator.perf("screen-read source=ax app=\(context.app.bundleID) result=unreadable "
                                       + "ms=\(Self.ms(ContinuousClock.now - started))")
            return .unreadable
        }
        var names: [String] = []
        for line in lines {
            if case .them(let name?) = line.speaker, !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        axSenders = (context.field, names)
        let result = AXChatScreen.render(lines, senderNames: senderNames, maxCharacters: Self.maxCharacters,
                                         fieldBefore: context.before, fieldAfter: context.after,
                                         draftLines: kind == .web)
        SuggestionCoordinator.perf("screen-read source=ax app=\(context.app.bundleID) result=ok lines=\(lines.count) "
                                   + "chars=\(result?.text.count ?? 0) ms=\(Self.ms(ContinuousClock.now - started))")
        let newMessage = self.context?.field == context.field
            && noteTheirs(lines.last { if case .them = $0.speaker { true } else { false } }?.text,
                          growsWhileWritten: kind == .claude)
        guard let result else { return .read(nil, newMessage: newMessage) }
        var excerpt = ScreenExcerpt(text: result.text, capturedAt: .now, signature: result.signature)
        excerpt.readByAccessibility = true
        return .read(excerpt, newMessage: newMessage)
    }

    /// Whether `theirs` (someone else's newest message) is a new one to answer. The first read of a box
    /// only sets where it starts. Where a reply grows as it is written (Claude), it counts once it has
    /// stopped changing between two reads, the second made `replySettle` after the first, so a reply
    /// being written doesn't ask for a suggestion on every read.
    private func noteTheirs(_ theirs: String?, growsWhileWritten: Bool) -> Bool {
        guard let theirs else { return false }
        guard let previous = lastTheirs else {
            lastTheirs = theirs
            return false
        }
        guard theirs != previous else {
            theirsCandidate = nil
            return false
        }
        if !growsWhileWritten || theirs == theirsCandidate {
            lastTheirs = theirs
            theirsCandidate = nil
            return true
        }
        theirsCandidate = theirs
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.replySettle)
            guard !Task.isCancelled, let self else { return }
            self.settleTask = nil
            self.fetch(.conversationChanged)
        }
        return false
    }

    private static func ms(_ d: Duration) -> Int {
        Int(Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
    }

    /// Eval only: the screenshot read beside the Accessibility one for `field`, when dual reads are on.
    func alternateExcerptText(for field: FieldID, policy: AppPolicy) -> String? {
        guard let alternate, alternate.field == field, alternate.capturedAt == cache?.excerpt.capturedAt,
              excerptReadByAccessibility(for: field, policy: policy) else { return nil }
        return alternate.text
    }

    /// Whether the usable excerpt for `field` was read through Accessibility (diagnostics).
    func excerptReadByAccessibility(for field: FieldID, policy: AppPolicy) -> Bool {
        ScreenContextDecision.usableExcerpt(cachedField: cache?.field, excerpt: cache?.excerpt, field: field,
                                            globallyEnabled: globallyEnabled, policy: gated(policy))?
            .readByAccessibility ?? false
    }
}
