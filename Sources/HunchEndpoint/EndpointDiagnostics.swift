// What the endpoint engine hands the diagnostic console. Built only while the console window is open
// (`DiagnosticRecorder.shared.isEnabled`). Observation only: nothing here changes a request.
import Foundation
import HunchCore
import HunchPrompt

enum EndpointDiagnostics {
    /// The prompt as it went over the wire (after the off-Mac redaction in `outbound`).
    static func prompt(_ framed: FramedPrompt) -> DiagnosticPrompt {
        let segments = framed.segments.map {
            DiagnosticPromptSegment(text: $0.text, label: $0.label, isControl: $0.kind == .control)
        }
        return DiagnosticPrompt(framerID: framed.framerID, requiredPrefix: framed.requiredPrefix, segments: segments,
                                promptTokens: CharacterTokenCounter().tokenCount(segments.map(\.text).joined()),
                                notes: framed.budgetNotes)
    }

    /// The "Framer and model" section, with where the request went.
    private static func framerSection(_ prompt: DiagnosticPrompt, config: EndpointConfig, url: URL) -> DiagnosticSection {
        DiagnosticSection("Framer and model", [
            .init("Framer", prompt.framerName),
            .init("Model", config.model),
            .init("Sent to", shown(url)),
        ])
    }

    /// The address without its query (it may carry a key).
    static func shown(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        if parts.query != nil { parts.query = "…" }
        parts.user = nil
        parts.password = nil
        return parts.string ?? url.absoluteString
    }

    /// The note every endpoint entry carries: what differs from a local request.
    private static func note(isLoopback: Bool, extra: String? = nil) -> String {
        var lines = ["Online model: no per-word confidence, and the token count is an estimate."]
        if !isLoopback {
            lines.append("Screen text, clipboard, text after the cursor, writing samples, learned words and the app or site were not sent; "
                         + "secrets in what was sent were masked. The prompt above is what was sent.")
        }
        if let extra { lines.append(extra) }
        return lines.joined(separator: " ")
    }

    private static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    /// A finished suggestion request.
    static func suggestion(_ request: CompletionRequest, framed: FramedPrompt, config: EndpointConfig, url: URL,
                           raw: String, mismatch: Bool, outcome: PostOutcome,
                           timings: CompletionTimings) -> DiagnosticRecord {
        let prompt = prompt(framed)
        var sections = DiagnosticSections.forInput(request.input, bias: request.bias, notes: request.learnedNotes)
        sections.insert(framerSection(prompt, config: config, url: url), at: min(1, sections.count))
        sections.append(DiagnosticSections.budget(prompt))
        var fate = DiagnosticFate.pending
        if case .suppress(let reason) = outcome {
            fate = .suppressed(reason, detail: mismatch
                ? "the reply didn't start with the end of your text, so it answered instead of continuing" : nil)
        }
        let isLoopback = EndpointURLPolicy.isLoopback(config.baseURL)
        return DiagnosticRecord(
            requestKey: request.id.raw, kind: .suggestion,
            appName: request.input.appName ?? request.context.app.localizedName,
            domain: request.context.urlHost ?? request.input.domain, windowTitle: request.input.windowTitle,
            model: config.model, servePath: "online", sections: sections, prompt: prompt,
            output: DiagnosticOutput(text: raw), fate: fate, timing: DiagnosticTiming(timings),
            note: note(isLoopback: isLoopback))
    }

    /// A suggestion request that failed (not one that was cancelled).
    static func failedSuggestion(_ request: CompletionRequest, framed: FramedPrompt, config: EndpointConfig, url: URL,
                                 error: any Error, elapsed: Duration) -> DiagnosticRecord {
        let prompt = prompt(framed)
        var sections = DiagnosticSections.forInput(request.input, bias: request.bias, notes: request.learnedNotes)
        sections.insert(framerSection(prompt, config: config, url: url), at: min(1, sections.count))
        let why = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return DiagnosticRecord(
            requestKey: request.id.raw, kind: .suggestion,
            appName: request.input.appName ?? request.context.app.localizedName,
            domain: request.context.urlHost ?? request.input.domain, windowTitle: request.input.windowTitle,
            model: config.model, servePath: "online", sections: sections, prompt: prompt,
            timing: DiagnosticTiming(totalMs: ms(elapsed)),
            note: "The request failed: \(why)")
    }

    /// A finished (or failed) Write for me, dictation cleanup or quick-replies request.
    static func write(_ request: WriteRequest, framed: FramedPrompt, config: EndpointConfig, url: URL,
                      raw: String?, cleaned: String?, error: (any Error)?, elapsed: Duration) -> DiagnosticRecord {
        let prompt = prompt(framed)
        let kind: DiagnosticKind = request.dictation != nil ? .dictation
            : request.replies != nil ? .suggestedReplies : .writeForMe
        var sections = request.dictation.map(DiagnosticSections.forDictation)
            ?? request.replies.map { DiagnosticSections.forReplies(request, replies: $0, raw: raw ?? "", scores: []) }
            ?? DiagnosticSections.forWrite(request)
        sections.insert(framerSection(prompt, config: config, url: url), at: min(1, sections.count))
        sections.append(DiagnosticSections.budget(prompt))
        var extra: String?
        if let error {
            extra = "The request failed: \((error as? LocalizedError)?.errorDescription ?? String(describing: error))"
        } else if let raw, raw != cleaned {
            extra = "The model's text is shown above; the draft the app uses is that text after clean-up."
        }
        let replies = request.replies != nil
        return DiagnosticRecord(
            requestKey: replies ? request.id.raw : nil, kind: kind,
            appName: request.dictation?.context.appName ?? request.context.appName,
            domain: request.context.domain, windowTitle: request.context.windowTitle, model: config.model,
            servePath: "online", sections: sections, prompt: prompt, output: raw.map { DiagnosticOutput(text: $0) },
            fate: replies && error == nil ? .pending : .notApplicable,
            timing: DiagnosticTiming(totalMs: ms(elapsed)),
            note: note(isLoopback: EndpointURLPolicy.isLoopback(config.baseURL), extra: extra))
    }
}
