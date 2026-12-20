import Foundation

/// One Strong pass's model work, between reading the field and putting changes in
/// (`AutocorrectFollowUp.rewriteAtPause`): the model's answer guarded into edits (`FieldRewrite`),
/// rescans while a non-word is left (`RewriteRescan`, `docs/features/strong-rescan.md`), the
/// answer mapped back over Hunch's own fixes (`RewriteOwnFixes.mapBack`), disputed own fixes scored
/// and arbitrated, and changes the field already got or turned back dropped (`RewriteEchoGuard`).
///
/// No field access: the app passes the target as sent, the model calls and a clock, and puts the
/// edits in. Main actor like the pass that runs it (the model calls hop to the model themselves).
public enum StrongPass {
    /// One disputed own fix as scored.
    public struct Scored: Sendable, Equatable {
        public var dispute: OwnFixDispute
        public var scores: [Float]
        /// The reading the pass keeps: the model's verdict, else the rule's (`readings[0]`).
        public var chosen: String
    }

    /// What the pass did, for the log.
    public struct Report: Sendable, Equatable {
        /// Model answers taken in all (1: no rescan).
        public var scans = 1
        /// Time from the first answer to the end of the rescans.
        public var laterScans: Duration = .zero
        /// Disputed own fixes scored, in order, and the time scoring took (nil: nothing scored).
        public var scored: [Scored] = []
        public var scoring: Duration?
        /// Disputes the model's scores overruled.
        public var overruled = 0
        /// The guard's result the edits came from (its `rejected` changes, for the log).
        public var result = FieldRewrite.Result(edits: [], rejected: [])
        /// Changes before the echo guard, those over Hunch's own fixes sent as typed, and how many
        /// the echo guard dropped.
        public var changes = 0
        public var overOwnFixes = 0
        public var echoesDropped = 0
    }

    public enum Outcome: Sendable, Equatable {
        /// The model gave no answer.
        case noAnswer
        /// The pass's task was cancelled (focus left). `quietly`: after the first answer was
        /// guarded, where the pass always dropped without a log line.
        case cancelled(quietly: Bool)
        /// The edits to put in (possibly none), and what the pass did.
        case edits([OwnFixEdit], Report)
    }

    /// Runs the pass on `sent` (the target with Hunch's own fixes as typed). `generate` answers with
    /// the model's copy of a target; `score` scores continuations of a head (nil: no arbitration, the
    /// rule decides). `echo` is read once the edits are known.
    @MainActor
    public static func run(sent: AsTypedTarget, options: RewriteOptions, isKnownWord: @escaping (String) -> Bool,
                           isCommonWord: @escaping (String) -> Bool, keptRules: RewriteOwnFixes.KeptTypedRules,
                           echo: () -> RewriteEchoGuard?, now: () -> ContinuousClock.Instant = { .now },
                           generate: (RewriteTarget) async -> String?,
                           score: ((_ head: String, _ continuations: [String]) async -> [Float]?)?) async -> Outcome {
        guard var revised = await generate(sent.target) else { return .noAnswer }
        guard !Task.isCancelled else { return .cancelled(quietly: false) }
        var report = Report()
        var result = FieldRewrite.edits(target: sent.target, revised: revised, options: options)
        // Rescan: while the held text (the changes so far, in memory) still has a non-word, the same
        // request runs on it, up to `maxScans` in all; each answer is guarded against what was typed,
        // and only the last one taken goes in.
        var held = RewriteRescan.heldText(result.edits, on: sent.target)
        let laterStart = now()
        var lastScan: Duration = .zero
        while report.scans < RewriteRescan.maxScans,
              RewriteRescan.wantsScan(after: result, held: held, target: sent.target, kept: options.keptWords,
                                      skipsQuotes: options.leavesQuotes, isKnownWord: isKnownWord) {
            // Within the time cap: a scan starts only if one more like the last still fits.
            guard now() - laterStart + lastScan <= RewriteRescan.laterScansCap else { break }
            let scanStart = now()
            guard let answer = await generate(RewriteRescan.heldTarget(held, from: sent.target)) else { break }
            lastScan = now() - scanStart
            report.scans += 1
            guard case .taken(let combined, let next, let changed) = RewriteRescan.combine(
                revised: answer, target: sent.target, previousHeld: held, options: options) else { break }
            result = combined
            revised = answer
            held = next
            if !changed { break }
        }
        guard !Task.isCancelled else { return .cancelled(quietly: true) }
        report.laterScans = now() - laterStart
        report.result = result
        let collected = DisputeSink()
        var edits = RewriteOwnFixes.mapBack(result, revised: revised, on: sent, options: options,
                                            isKnownWord: isKnownWord, isCommonWord: isCommonWord, keptRules: keptRules,
                                            arbitrated: score == nil ? [] : OwnFixDispute.Kind.app,
                                            disputes: { collected.items.append($0) })
        if let score, !collected.items.isEmpty {
            let started = now()
            var verdicts: [Range<Int>: String] = [:]
            for d in collected.items {
                let (head, continuations) = d.scoring
                guard let scores = await score(head, continuations) else { continue }
                if let v = RewriteOwnFixes.arbitrate(d, scores: scores) { verdicts[d.range] = v }
                report.scored.append(Scored(dispute: d, scores: scores, chosen: verdicts[d.range] ?? d.readings[0]))
            }
            report.scoring = now() - started
            report.overruled = verdicts.count
            if !verdicts.isEmpty {
                edits = RewriteOwnFixes.mapBack(result, revised: revised, on: sent, options: options,
                                                isKnownWord: isKnownWord, isCommonWord: isCommonWord,
                                                keptRules: keptRules, arbitrated: OwnFixDispute.Kind.app,
                                                verdicts: verdicts)
            }
        }
        guard !Task.isCancelled else { return .cancelled(quietly: true) }
        report.changes = edits.count
        report.overOwnFixes = edits.filter { $0.typed != nil }.count
        // A change the field already got, or one that turns the host's form of Hunch's typing back:
        // making it again would only loop against the host.
        if let echo = echo() {
            edits.removeAll { !echo.allows($0.edit) }
            report.echoesDropped = report.changes - edits.count
        }
        return .edits(edits, report)
    }

    /// Collects the disputes `mapBack` reports.
    @MainActor private final class DisputeSink { var items: [OwnFixDispute] = [] }
}
