// Write for me on a local model: one long generation on the host's executor, streamed.
import Foundation
import HunchCore
import HunchDecode
import HunchPrompt
import HunchLlama
import HunchText
import Synchronization

/// Generates write-for-me drafts with a local model. An instruct model gets the chat prompt; a base
/// model (the user's "try the base model" choice) gets the document prompt, which is weaker.
///
/// Decoding is greedy with a light repetition penalty, stops at the end-of-generation token, a
/// token cap, or (base models) where the document would start a new entry. Never logs text.
public final class LocalWriter: WriteGenerating, WritePrefilling {
    private let host: any ModelHosting
    private let framer = WriteForMeFramer()
    private let promptTokenBudget: Int
    private let maxTokens: Int
    /// Request ids for the host's latest-wins executor. A host of its own uses one id for everything
    /// (`ownHostID`); the shared autocomplete host passes the coordinator's current id so the write
    /// isn't cancelled at once.
    private let nextID: @Sendable () -> RequestID
    /// The id of every request on a host only writers use. The app makes a new writer per draft, and the
    /// host outlives them: ids counted per writer started over below the host's watermark, so it refused
    /// them all, and a count shared by the writers would let a quick reply cancel a draft. With one id the
    /// requests take turns, and a writer stops its own (`cancelWrites`).
    public static let ownHostID = RequestID(1)
    /// The model last seen loaded, and which one it was: kept across idle releases.
    private let lastLoaded = Mutex<(entry: ModelEntryID, profile: ModelProfile)?>(nil)
    private let active = Mutex<Task<String, any Error>?>(nil)
    fileprivate let lastReplyScoresBox = Mutex<[ReplyScore]>([])
    /// The scores of the replies the last suggested-replies request wrote (`ReplyScoring`).
    public var lastReplyScores: [ReplyScore] { lastReplyScoresBox.withLock { $0 } }
    fileprivate let lastNoneChanceBox = Mutex<Double?>(nil)
    /// The chance the last suggested-replies request gave, at its first token, to answering "nothing to
    /// reply to" (`ReplyRequest.noneMarker`), whatever it then wrote; nil without a first step.
    public var lastNoneChance: Double? { lastNoneChanceBox.withLock { $0 } }

    public init(host: any ModelHosting, promptTokenBudget: Int, maxTokens: Int = 900,
                nextID: @escaping @Sendable () -> RequestID = { LocalWriter.ownHostID }) {
        self.host = host
        self.promptTokenBudget = promptTokenBudget
        self.maxTokens = maxTokens
        self.nextID = nextID
    }

    public func cancelWrites() {
        active.withLock { $0?.cancel() }
    }

    public func write(_ request: WriteRequest, partial: @escaping @Sendable (String) -> Void) async throws -> String {
        let task = Task { try await Self.retryingSwap { try await self.run(request, partial: partial) } }
        let previous = active.withLock { slot -> Task<String, any Error>? in
            let old = slot
            slot = task
            return old
        }
        previous?.cancel()
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// The model to frame a prompt for, and which one it is. Loads it when it was released while idle, or
    /// swapped for another, since this writer last saw one ready.
    private func loadedModel(_ id: RequestID) async throws -> (entry: ModelEntryID, profile: ModelProfile) {
        var state = await host.state()
        let known = lastLoaded.withLock { $0 }
        let waits = switch state {
        case .ready: false
        case .releasedIdle(let entry), .loading(let entry, _): known?.entry != entry
        default: known == nil
        }
        if waits {
            try await host.withSession(id) { _ in }
            state = await host.state()
        }
        if case .ready(let entry, let profile) = state {
            lastLoaded.withLock { $0 = (entry, profile) }
            return (entry, profile)
        }
        guard let known else { throw WriteError.failed("the model is not loaded") }
        return known
    }

    /// Another model was loaded between framing the prompt and running it.
    struct ModelSwapped: Error {}

    /// The prompt was framed for `entry`: with another model loaded meanwhile (a Dynamic Power swap), its
    /// chat markers would be plain text there.
    static func requireModel(_ entry: ModelEntryID, in session: any LanguageModelSession) throws {
        if let actual = session.modelEntryID, actual != entry { throw ModelSwapped() }
    }

    /// Once more, framed for the new model, when the model was swapped before `body` ran.
    private static func retryingSwap(_ body: () async throws -> String) async throws -> String {
        do { return try await body() } catch is ModelSwapped { return try await body() }
    }

    private func run(_ request: WriteRequest, partial: @escaping @Sendable (String) -> Void) async throws -> String {
        let id = nextID()
        let (entry, profile) = try await loadedModel(id)

        let clock = ContinuousClock()
        let started = clock.now
        // The diagnostic console records only while its window is open (one atomic read otherwise).
        let capture = DiagnosticRecorder.shared.isEnabled ? WriterCapture() : nil
        let framed = framer.frame(request, profile: profile, budget: promptTokenBudget,
                                  counter: ApproximateTokenCounter())
        // A dictation's document prompt ends its line with the cleaned text.
        let stops = framed.style == .document ? (request.dictation == nil ? Self.documentStops : ["\n"]) : []
        let maxTokens = request.replies.map { min(self.maxTokens, $0.maxTokens) } ?? self.maxTokens
        let mode = request.mode, shape = request.shape
        // Suggested replies are a list the app parses: no draft clean-up.
        let isReplies = request.replies != nil
        let source = request.source
        let clean: @Sendable (String) -> String = {
            isReplies ? $0 : DraftCleanup.clean($0, mode: mode, shape: shape, source: source)
        }
        let raw = try await host.withSession(id) { session -> String in
            try Self.requireModel(entry, in: session)
            // With `PromptCacheSwitches.writerOwnCache` (on by default): the writer keeps its prompt in its own
            // parked slot (1) and reuses it, instead of re-reading from scratch on sequence 0 and
            // evicting the suggestion prompt there.
            let parking = PromptCacheSwitches.writerOwnCache
                ? (session as? any PromptParkingSession).flatMap { $0.parkSlots > 1 ? $0 : nil } : nil
            try parking?.swapParkedPrompt(slot: 1)
            defer { try? parking?.swapParkedPrompt(slot: 1) }
            let tokens = try session.tokenize(framed.segments, addBOS: profile.addsBOS)
            let plan = parking != nil
                ? Self.planner.plan(cached: session.retainedPromptTokens, next: tokens, capability: session.reuseCapability)
                : ReusePlan(action: .coldPrefill, tokensToDecode: tokens.count)
            _ = try session.syncPrompt(tokens, plan: plan)
            capture?.promptTokens = tokens.count
            capture?.prefilled = clock.now - started
            // Replies repeat their openers on purpose ("Skip testing…" after "Done testing…"): no penalty,
            // or the next reply swerves ("Okip").
            var steps: [ReplyStep] = []
            // A dictation clean-up, polish or spoken transform mostly copies its source: the source's
            // tokens are a draft the model checks several at a time (same text, fewer decodes).
            let copySource = isReplies || !Self.copyDecoding ? nil
                : request.dictation?.transcript ?? (mode == .polish || mode == .transform ? request.source : nil)
            let target = try copySource.map {
                try session.tokenize([PromptSegment(text: $0, kind: .content, stability: .perKeystroke)], addBOS: false)
            } ?? []
            let text = try Self.decode(session, maxTokens: maxTokens, stops: stops, penalty: isReplies ? 0 : Self.penalty,
                                       copying: target,
                                       progress: { text in
                partial(clean(text))
            }, finished: { reason, count in capture?.set(stop: reason, tokens: count) },
                                       trace: isReplies ? { steps.append($0) } : nil,
                                       lengthCurve: request.replies.flatMap { r in r.lengthCurve?.forKind(r.kind) })
            if isReplies {
                self.lastReplyScoresBox.withLock { $0 = ReplyScoring.score(steps) }
                self.lastNoneChanceBox.withLock { $0 = steps.first?.noneLogProb.map { Double(exp($0)) } }
            }
            return text
        }
        try Task.checkCancellation()
        let cleaned = clean(raw)
        if let capture {
            DiagnosticRecorder.shared.record(Self.diagnosticRecord(
                request, framed: framed, budget: promptTokenBudget, raw: raw, cleaned: cleaned, capture: capture,
                scores: isReplies ? lastReplyScores : [],
                model: profile.displayName, elapsed: clock.now - started))
        }
        return cleaned
    }

    /// Reads the prompt `request` will have, up to its source text (a dictation's transcript), into
    /// the writer's own parked slot, so `write` with the same context only reads the rest: the
    /// usual prefix reuse, exact. Loads the model if it was released. Does nothing without the
    /// writer's own slot (it would evict the suggestion prompt and the write would not reuse it).
    /// A newer request cancels it; whatever it read by then is kept.
    public func prefill(_ request: WriteRequest) async {
        guard PromptCacheSwitches.writerOwnCache, !Task.isCancelled else { return }
        let id = nextID()
        guard let (entry, profile) = try? await loadedModel(id), !Task.isCancelled else { return }
        let framed = framer.frame(request, profile: profile, budget: promptTokenBudget, counter: ApproximateTokenCounter())
        guard let source = framed.segments.firstIndex(where: { $0.label == "transcript" || $0.label == "source" }),
              source > 0 else { return }
        let head = Array(framed.segments[..<source])
        _ = try? await host.withSession(id) { session in
            try Self.requireModel(entry, in: session)
            guard let parking = (session as? any PromptParkingSession).flatMap({ $0.parkSlots > 1 ? $0 : nil }) else { return }
            try parking.swapParkedPrompt(slot: 1)
            defer { try? parking.swapParkedPrompt(slot: 1) }
            let tokens = try session.tokenize(head, addBOS: profile.addsBOS)
            let plan = Self.planner.plan(cached: session.retainedPromptTokens, next: tokens, capability: session.reuseCapability)
            _ = try session.syncPrompt(tokens, plan: plan)
        }
    }

    /// Why a draft stopped.
    enum StopCause: Sendable {
        case endOfGeneration, stopSequence, tokenCap, contextFull

        var words: String {
            switch self {
            case .endOfGeneration: "The model ended its turn."
            case .stopSequence: "The text reached a point where a base model's document would start something new, so writing stopped there."
            case .tokenCap: "The draft hit the token limit."
            case .contextFull: "The model's context filled up, so the draft stopped there."
            }
        }
    }

    /// Dictation cleanup and Write for me keep no per-token scores (the decode only keeps the best token
    /// after a repetition penalty), so the console shows their text and stop reason without percentages.
    private static func diagnosticRecord(_ request: WriteRequest, framed: FramedPrompt, budget: Int, raw: String,
                                         cleaned: String, capture: WriterCapture, scores: [ReplyScore], model: String,
                                         elapsed: Duration) -> DiagnosticRecord {
        let prompt = DiagnosticCapture.prompt(framed, promptTokens: capture.promptTokens ?? 0, budget: budget, report: nil)
        let kind: DiagnosticKind = request.dictation != nil ? .dictation
            : request.replies != nil ? .suggestedReplies : .writeForMe
        var sections = request.dictation.map(DiagnosticSections.forDictation)
            ?? request.replies.map { DiagnosticSections.forReplies(request, replies: $0, raw: raw, scores: scores) }
            ?? DiagnosticSections.forWrite(request)
        sections.insert(DiagnosticSection("Framer and model", [.init("Framer", prompt.framerName), .init("Model", model)]), at: 1)
        sections.append(DiagnosticSections.budget(prompt))
        let (stop, count) = capture.stop ?? (nil, 0)
        let output = DiagnosticOutput(text: raw, stopText: stop?.words, generatedTokens: count)
        let context = request.context
        let dictation = request.dictation?.context
        func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
        // Replies: the app fills in what became of the bubble (`.pending` until then), found by the
        // request's id.
        let replies = request.replies != nil
        return DiagnosticRecord(
            requestKey: replies ? request.id.raw : nil,
            kind: kind, appName: dictation?.appName ?? context.appName, domain: context.domain,
            windowTitle: context.windowTitle, model: model, sections: sections, prompt: prompt, output: output,
            fate: replies ? .pending : .notApplicable,
            timing: DiagnosticTiming(totalMs: ms(elapsed), promptSyncMs: capture.prefilled.map(ms)),
            note: cleaned == raw ? nil : "The model's text is shown above; the draft the app uses is that text after clean-up.")
    }

    /// Where a base model's document would go on past the draft.
    static let documentStops = ["\n\n\n", "\nTheir quick note", "\nTheir rough draft", "\nWhat they had to answer",
                                "\nThe full message", "\nThe same text after", "\nThe finished", "\nAbout the writer",
                                "\nHow they write", "\nForm:"]

    private static let noneIDCache = Mutex<(count: Int, ids: [Int])?>(nil)

    /// Token ids whose text (leading space allowed) starts the "nothing to reply to" marker with at least
    /// two of its letters, case as written ("NO", "NON", "NONE"), found once per vocabulary size.
    static func noneTokenIDs(_ vocab: any VocabularyTable, count: Int) -> [Int] {
        if let cached = noneIDCache.withLock({ $0 }), cached.count == count { return cached.ids }
        let marker = ReplyRequest.noneMarker
        var ids: [Int] = []
        for i in 0..<count {
            let text = String(decoding: vocab.bytes(TokenID(i)), as: UTF8.self)
            let core = text.hasPrefix(" ") ? String(text.dropFirst()) : text
            if core.count >= 2, marker.hasPrefix(core) { ids.append(i) }
        }
        noneIDCache.withLock { $0 = (count, ids) }
        return ids
    }

    /// `ReplyGate`: the chance the model answers "yes" to "is a message on this screen waiting for my reply?"
    /// (one prefill, nothing generated). Nil for a base model (no chat markers).
    public func replyWaitingChance(screen: String) async throws -> Double? {
        let id = nextID()
        let (entry, profile) = try await loadedModel(id)
        guard let markers = profile.markers else { return nil }
        let segments = ReplyGate.segments(screen: screen, markers: markers)
        let addBOS = profile.addsBOS
        return try await host.withSession(id) { session in
            try Self.requireModel(entry, in: session)
            let tokens = try session.tokenize(segments, addBOS: addBOS)
            _ = try session.syncPrompt(tokens, plan: ReusePlan(action: .coldPrefill, tokensToDecode: tokens.count))
            var lp: [Float] = []
            try session.logProbs(.primary, into: &lp)
            let vocab = session.vocabulary
            return ReplyGate.yesChance(logProbs: lp) { String(decoding: vocab.bytes(TokenID($0)), as: UTF8.self) }
        }
    }

    /// `ReplyKind`: each kind's chance for the newest message on screen (one prefill, nothing generated).
    /// Nil for a base model (no chat markers).
    public func replyKindChances(screen: String) async throws -> [ReplyKind: Double]? {
        let id = nextID()
        let (entry, profile) = try await loadedModel(id)
        guard let markers = profile.markers else { return nil }
        let segments = ReplyKind.segments(screen: screen, markers: markers)
        let addBOS = profile.addsBOS
        return try await host.withSession(id) { session in
            try Self.requireModel(entry, in: session)
            let tokens = try session.tokenize(segments, addBOS: addBOS)
            _ = try session.syncPrompt(tokens, plan: ReusePlan(action: .coldPrefill, tokensToDecode: tokens.count))
            var lp: [Float] = []
            try session.logProbs(.primary, into: &lp)
            let vocab = session.vocabulary
            return ReplyKind.chances(logProbs: lp) { String(decoding: vocab.bytes(TokenID($0)), as: UTF8.self) }
        }
    }

    /// `HUNCH_WRITER_COPY=0` turns copy decoding off (A/B measurements).
    static let copyDecoding = ProcessInfo.processInfo.environment["HUNCH_WRITER_COPY"] != "0"

    /// Greedy decode with a repetition penalty; `progress` gets the text so far every few tokens.
    /// With `copying` tokens (the text the answer mostly copies) and no `trace`, the same greedy
    /// choices are made through `copyDecode`, which verifies several draft tokens per decode.
    static func decode(_ session: any LanguageModelSession, maxTokens: Int, stops: [String],
                       penalty: Float = LocalWriter.penalty, copying target: [TokenID] = [],
                       progress: (String) -> Void, finished: ((StopCause, Int) -> Void)? = nil,
                       trace: ((ReplyStep) -> Void)? = nil, lengthCurve: ReplyLengthCurve? = nil) throws -> String {
        if !target.isEmpty, trace == nil, session.reuseCapability != .checkpoint,
           let speculative = session as? any SpeculativeSession {
            return try copyDecode(speculative, copying: target, maxTokens: maxTokens, stops: stops, penalty: penalty,
                                  progress: progress, finished: finished)
        }
        let vocab = session.vocabulary
        // Suggested replies: each chosen token's log-prob and the chance of ending the turn there.
        let stopIDs: [Int] = trace == nil ? [] : endOfGenerationIDs(vocab)
        // Quick replies' length curve: the tokens that end a reply get a bonus that grows with its words.
        let enders: [Int] = lengthCurve == nil ? [] : replyEndIDs(vocab)
        var logProbs: [Float] = []
        var bytes: [UInt8] = []
        var recent: [TokenID] = []
        var sinceReport = 0
        var cause = StopCause.tokenCap
        var generated = 0
        func text() -> String { String(decoding: validPrefix(bytes), as: UTF8.self) }
        for _ in 0..<maxTokens {
            if session.isCancellationRequested { throw CancellationError() }
            try session.logProbs(.primary, into: &logProbs)
            if penalty > 0 {
                for t in Set(recent.suffix(penaltyWindow)) where Int(t) < logProbs.count { logProbs[Int(t)] -= penalty }
            }
            // The trace keeps the model's own log-probs (confidence, stop chance), not the length bonus's.
            var bonus: Float = 0
            if let lengthCurve {
                bonus = lengthCurve.endBonus(words: ReplyLengthCurve.words(inLastLine: Substring(text())))
            }
            let unbiased = bonus > 0 ? logProbs : []
            if bonus > 0 {
                for i in enders where i < logProbs.count { logProbs[i] += bonus }
            }
            var best: TokenID = -1
            var bestScore = -Float.infinity
            for i in logProbs.indices where logProbs[i] > bestScore {
                let traits = vocab.traits(TokenID(i))
                if traits.contains(.unused) || (traits.contains(.control) && !traits.contains(.endOfGeneration)) {
                    continue
                }
                best = TokenID(i)
                bestScore = logProbs[i]
            }
            guard best >= 0, !vocab.traits(best).contains(.endOfGeneration) else {
                cause = .endOfGeneration
                break
            }
            if bonus > 0 {
                logProbs = unbiased
                bestScore = logProbs[Int(best)]
            }
            if let trace {
                let stop = stopIDs.lazy.filter { $0 < logProbs.count }.map { logProbs[$0] }.max() ?? -.infinity
                // First step: how much the model leaned to "NONE" (any token that starts it: "NO", "NON", "NONE").
                var none: Float?
                if generated == 0 {
                    let ids = noneTokenIDs(vocab, count: logProbs.count)
                    let top = ids.map { logProbs[$0] }.max() ?? -.infinity
                    none = top == -.infinity ? -.infinity : top + log(ids.map { exp(logProbs[$0] - top) }.reduce(0, +))
                }
                trace(ReplyStep(bytes: Array(vocab.bytes(best)), logProb: bestScore, stopLogProb: stop, noneLogProb: none))
            }
            bytes.append(contentsOf: vocab.bytes(best))
            recent.append(best)
            generated += 1
            if !stops.isEmpty {
                let current = text()
                if let stop = stops.compactMap({ current.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
                    finished?(.stopSequence, generated)
                    return String(current[..<stop.lowerBound])
                }
            }
            sinceReport += 1
            if sinceReport >= 3 {
                sinceReport = 0
                progress(text())
            }
            do {
                try session.step([(.primary, best)])
            } catch LlamaError.contextFull {
                cause = .contextFull
                break  // the draft so far is all that fits
            }
        }
        finished?(cause, generated)
        return text()
    }

    /// The greedy pick `decode` makes: `recent` tokens penalized (in place), never an unused or
    /// control token (end of generation aside). -1 when nothing qualifies.
    static func penalizedPick(_ logProbs: inout [Float], recent: [TokenID], penalty: Float,
                              vocab: any VocabularyTable) -> TokenID {
        if penalty > 0 {
            for t in Set(recent.suffix(penaltyWindow)) where Int(t) < logProbs.count { logProbs[Int(t)] -= penalty }
        }
        var best: TokenID = -1
        var bestScore = -Float.infinity
        for i in logProbs.indices where logProbs[i] > bestScore {
            let traits = vocab.traits(TokenID(i))
            if traits.contains(.unused) || (traits.contains(.control) && !traits.contains(.endOfGeneration)) {
                continue
            }
            best = TokenID(i)
            bestScore = logProbs[i]
        }
        return best
    }

    /// `decode` without a trace, as copy decoding (see `LocalRewriter.copyDecode`): each decode
    /// appends the chosen token plus up to `LocalRewriter.draftLength` tokens of `target` that
    /// follow where the answer has reached, with logits for each; the draft is kept for as long as
    /// the greedy pick (penalty included) agrees with it. Every token is still the pick from the row
    /// after exactly the tokens before it, with the same stops, progress and token cap, so the text
    /// is the same (up to the numerics of a batched versus a single-token decode).
    static func copyDecode(_ session: any SpeculativeSession, copying target: [TokenID], maxTokens: Int,
                           stops: [String], penalty: Float, progress: (String) -> Void,
                           finished: ((StopCause, Int) -> Void)?) throws -> String {
        let vocab = session.vocabulary
        var logProbs: [Float] = []
        var bytes: [UInt8] = []
        var recent: [TokenID] = []
        var sinceReport = 0
        var cause = StopCause.tokenCap
        var cursor = 0
        // Rows decoded past the current position (`row` = the next one to read); `live` = a
        // speculation is in place, otherwise sequence 0's own row is read.
        var draft: [TokenID] = []
        var row = 0
        var live = false
        defer { if live { session.settleSpeculation(keeping: row) } }
        func text() -> String { String(decoding: validPrefix(bytes), as: UTF8.self) }
        while recent.count < maxTokens {
            if session.isCancellationRequested { throw CancellationError() }
            if live { try session.logProbs(speculated: row, into: &logProbs) } else { try session.logProbs(.primary, into: &logProbs) }
            let best = penalizedPick(&logProbs, recent: recent, penalty: penalty, vocab: vocab)
            guard best >= 0, !vocab.traits(best).contains(.endOfGeneration) else {
                cause = .endOfGeneration
                break
            }
            bytes.append(contentsOf: vocab.bytes(best))
            recent.append(best)
            if !stops.isEmpty {
                let current = text()
                if let stop = stops.compactMap({ current.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
                    finished?(.stopSequence, recent.count)
                    return String(current[..<stop.lowerBound])
                }
            }
            sinceReport += 1
            if sinceReport >= 3 {
                sinceReport = 0
                progress(text())
            }
            if live, row < draft.count, draft[row] == best {
                row += 1  // already decoded
                continue
            }
            if live {
                session.settleSpeculation(keeping: row)
                live = false
            }
            var next = LocalRewriter.copyDraft(answer: recent, target: target, cursor: &cursor)
            next = Array(next.prefix(max(0, min(LocalRewriter.draftLength, maxTokens - recent.count - 1))))
            if !next.isEmpty {
                // The shared cache may have no room for the whole draft where one token still fits
                // (parked prompts use it too): a full cache falls back to the single step below,
                // which stops the draft exactly where the plain loop would. `speculate` has rolled
                // sequence 0 back already.
                do {
                    try session.speculate([best] + next)
                } catch LlamaError.contextFull {}
                if session.speculatedTokens.count == next.count + 1 {
                    draft = [best] + next
                    row = 1
                    live = true
                    continue
                }
            }
            do {
                try session.step([(.primary, best)])
            } catch LlamaError.contextFull {
                cause = .contextFull
                break
            }
        }
        finished?(cause, recent.count)
        return text()
    }

    /// End-of-turn token ids, found once per vocabulary (by size: one model family shares them).
    private static let stopIDCache = Mutex<[Int: [Int]]>([:])
    /// Tokens that end a quick reply (`ReplyLengthCurve.endsReply`), per vocabulary size.
    static func replyEndIDs(_ vocab: any VocabularyTable) -> [Int] {
        if let ids = replyEndIDCache.withLock({ $0[vocab.count] }) { return ids }
        let ids = (0..<vocab.count).filter {
            let traits = vocab.traits(TokenID($0))
            return !traits.contains(.unused) && !traits.contains(.control) && ReplyLengthCurve.endsReply(vocab.bytes(TokenID($0)))
        }
        replyEndIDCache.withLock { $0[vocab.count] = ids }
        return ids
    }
    static let replyEndIDCache = Mutex<[Int: [Int]]>([:])

    static func endOfGenerationIDs(_ vocab: any VocabularyTable) -> [Int] {
        if let ids = stopIDCache.withLock({ $0[vocab.count] }) { return ids }
        let ids = (0..<vocab.count).filter { vocab.traits(TokenID($0)).contains(.endOfGeneration) }
        stopIDCache.withLock { $0[vocab.count] = ids }
        return ids
    }

    /// Penalty on the log-prob of tokens used in the last `penaltyWindow` tokens: enough to stop
    /// greedy loops, small enough to leave names and numbers alone.
    static let penalty: Float = 0.6
    static let planner = DefaultReusePlanner()
    static let penaltyWindow = 48

    /// Bytes up to the last complete UTF-8 character (a token can end mid-character).
    static func validPrefix(_ bytes: [UInt8]) -> ArraySlice<UInt8> {
        var i = bytes.count - 1
        var steps = 0
        while i >= 0, steps < 4, bytes[i] & 0xC0 == 0x80 {
            i -= 1
            steps += 1
        }
        guard i >= 0 else { return bytes[...] }
        let lead = bytes[i]
        let need = lead & 0x80 == 0 ? 1 : lead & 0xE0 == 0xC0 ? 2 : lead & 0xF0 == 0xE0 ? 3 : 4
        return bytes.count - i < need ? bytes[..<i] : bytes[...]
    }
}

/// About four characters per token: framing only needs a safe upper bound for prose.
struct ApproximateTokenCounter: TokenCounting {
    func tokenCount(_ text: String) -> Int { (text.utf8.count + 2) / 3 }
}

/// A draft's prompt size and stop reason, collected for the diagnostic console.
final class WriterCapture: Sendable {
    private struct State {
        var promptTokens: Int?
        var stop: (LocalWriter.StopCause, Int)?
        var prefilled: Duration?
    }
    private let state = Mutex(State())
    var promptTokens: Int? {
        get { state.withLock { $0.promptTokens } }
        set { state.withLock { $0.promptTokens = newValue } }
    }
    /// Time from the request's start to the prompt being read (queueing for the model included).
    var prefilled: Duration? {
        get { state.withLock { $0.prefilled } }
        set { state.withLock { $0.prefilled = newValue } }
    }
    var stop: (LocalWriter.StopCause, Int)? { state.withLock { $0.stop } }
    func set(stop: LocalWriter.StopCause, tokens: Int) { state.withLock { $0.stop = (stop, tokens) } }
}

// MARK: - Direct prompts

extension LocalWriter: DirectPromptGenerating {
    public func cancelChats() { cancelWrites() }

    /// The turns in the model's own chat markers, nothing added. Oldest turns drop first when the
    /// conversation outgrows the prompt budget (the newest prompt always stays).
    static func chatSegments(_ turns: [ChatTurn], markers: ChatMarkers, budget: Int,
                             counter: any TokenCounting) -> [PromptSegment] {
        var kept: [ChatTurn] = []
        var used = 0
        for turn in turns.reversed() {
            let cost = counter.tokenCount(turn.text) + 8
            if !kept.isEmpty, used + cost > budget { break }
            kept.insert(turn, at: 0)
            used += cost
        }
        // A conversation must open with the user's turn.
        while kept.first?.role == .assistant { kept.removeFirst() }
        var segments: [PromptSegment] = []
        for turn in kept {
            let open = turn.role == .user ? markers.userOpen : markers.assistantOpen
            segments.append(PromptSegment(text: open, kind: .control, stability: .perKeystroke))
            segments.append(PromptSegment(text: turn.text, kind: .content, stability: .perKeystroke))
            segments.append(PromptSegment(text: markers.turnClose, kind: .control, stability: .perKeystroke))
        }
        segments.append(PromptSegment(text: markers.assistantOpen, kind: .control, stability: .perKeystroke))
        if let off = markers.reasoningOff {
            segments.append(PromptSegment(text: off, kind: .control, stability: .perKeystroke))
        }
        return segments
    }

    public func chat(_ turns: [ChatTurn], partial: @escaping @Sendable (String) -> Void) async throws -> String {
        let task = Task { try await Self.retryingSwap { try await self.runChat(turns, partial: partial) } }
        let previous = active.withLock { slot -> Task<String, any Error>? in
            let old = slot
            slot = task
            return old
        }
        previous?.cancel()
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func runChat(_ turns: [ChatTurn], partial: @escaping @Sendable (String) -> Void) async throws -> String {
        let id = nextID()
        let (entry, profile) = try await loadedModel(id)
        guard profile.isInstruct, let markers = profile.markers else {
            throw WriteError.failed("the local model isn't a chat (instruct) model")
        }
        let segments = Self.chatSegments(turns, markers: markers, budget: promptTokenBudget,
                                         counter: ApproximateTokenCounter())
        let maxTokens = self.maxTokens
        let raw = try await host.withSession(id) { session -> String in
            try Self.requireModel(entry, in: session)
            let tokens = try session.tokenize(segments, addBOS: profile.addsBOS)
            _ = try session.syncPrompt(tokens, plan: ReusePlan(action: .coldPrefill, tokensToDecode: tokens.count))
            return try Self.decode(session, maxTokens: maxTokens, stops: [], penalty: 0, progress: { partial($0) })
        }
        try Task.checkCancellation()
        return raw
    }
}
