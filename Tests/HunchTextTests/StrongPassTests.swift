import Foundation
import Testing
@testable import HunchText

/// One Strong pass's model work (`StrongPass.run`): rescans, their caps, cancelling, and the echo guard.
@MainActor
struct StrongPassTests {
    private static let typos = ["realy": "really", "thnik": "think", "becuase": "because", "tomorow": "tomorrow"]
    private let known: (String) -> Bool = { StrongPassTests.typos[$0.lowercased()] == nil }

    private func sent(_ before: String) -> AsTypedTarget {
        RewriteOwnFixes.asTyped(RewriteTarget.find(before: before, finished: true)!, fixes: [])
    }

    /// `text` with the first `n` typos (in `order`) fixed.
    private func fixed(_ text: String, _ n: Int, order: [String]) -> String {
        order.prefix(n).reduce(text) { $0.replacingOccurrences(of: $1, with: Self.typos[$1]!) }
    }

    private func run(_ s: AsTypedTarget, echo: RewriteEchoGuard? = nil, now: @escaping () -> ContinuousClock.Instant = { .now },
                     generate: (RewriteTarget) async -> String?) async -> StrongPass.Outcome {
        await StrongPass.run(sent: s, options: RewriteOptions(), isKnownWord: known, isCommonWord: { _ in true },
                             keptRules: [], echo: { echo }, now: now, generate: generate, score: nil)
    }

    private func applied(_ outcome: StrongPass.Outcome, to before: String) -> String? {
        guard case .edits(let edits, _) = outcome else { return nil }
        return FieldRewrite.apply(edits.map(\.edit), to: before)
    }

    private func report(_ outcome: StrongPass.Outcome) -> StrongPass.Report? {
        guard case .edits(_, let r) = outcome else { return nil }
        return r
    }

    @Test func noAnswerDoesNothing() async {
        #expect(await run(sent("i realy think so. ")) { _ in nil } == .noAnswer)
    }

    @Test func oneAnswerWithNothingLeftIsOneScan() async {
        let before = "i realy think so. "
        let s = sent(before)
        let out = await run(s) { t in t.text.replacingOccurrences(of: "realy", with: "really") }
        #expect(applied(out, to: before) == "i really think so. ")
        #expect(report(out)?.scans == 1)
        #expect(report(out)?.changes == 1)
    }

    @Test func aNonWordLeftAsksAgainOnTheHeldText() async {
        let before = "i realy thnik so. "
        let s = sent(before)
        var asked: [String] = []
        let out = await run(s) { t in
            asked.append(t.text)
            // The first answer misses "thnik"; the rescan, given the held text, catches it.
            return asked.count == 1 ? t.text.replacingOccurrences(of: "realy", with: "really")
                : t.text.replacingOccurrences(of: "thnik", with: "think")
        }
        #expect(asked.count == 2)
        #expect(asked.last?.contains("really thnik") == true)
        #expect(applied(out, to: before) == "i really think so. ")
        #expect(report(out)?.scans == 2)
    }

    @Test func atMostThreeScans() async {
        let order = ["realy", "thnik", "becuase", "tomorow"]
        let before = "i realy thnik becuase tomorow we go. "
        let s = sent(before)
        var calls = 0
        let out = await run(s) { _ in
            calls += 1
            return fixed(s.target.text, calls, order: order)
        }
        #expect(calls == 3)
        #expect(report(out)?.scans == 3)
        #expect(applied(out, to: before) == "i really think because tomorow we go. ")
    }

    @Test func noRescanPastTheTimeCap() async {
        let order = ["realy", "thnik", "becuase", "tomorow"]
        let before = "i realy thnik becuase tomorow we go. "
        let s = sent(before)
        var clock = ContinuousClock.now
        var calls = 0
        let out = await run(s, now: { clock }) { _ in
            calls += 1
            // Each later scan takes 1.5 s: one more like it would run past the 2 s cap.
            if calls > 1 { clock += .milliseconds(1500) }
            return fixed(s.target.text, calls, order: order)
        }
        #expect(calls == 2)
        #expect(report(out)?.scans == 2)
        #expect(report(out)?.laterScans == .milliseconds(1500))
    }

    @Test func aRescanThatChangesNothingStops() async {
        let before = "i realy thnik so. "
        let s = sent(before)
        var calls = 0
        let out = await run(s) { t in
            calls += 1
            return t.text.replacingOccurrences(of: "realy", with: "really")
        }
        #expect(calls == 2)
        #expect(applied(out, to: before) == "i really thnik so. ")
    }

    @Test func cancelledAfterTheFirstAnswerIsDroppedWithALog() async {
        let task = Task { @MainActor in
            await run(sent("i realy think so. ")) { t in
                withUnsafeCurrentTask { $0?.cancel() }
                return t.text.replacingOccurrences(of: "realy", with: "really")
            }
        }
        #expect(await task.value == .cancelled(quietly: false))
    }

    @Test func cancelledDuringARescanIsDroppedQuietly() async {
        let task = Task { @MainActor in
            var calls = 0
            return await run(sent("i realy thnik so. ")) { t in
                calls += 1
                if calls == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                return calls == 1 ? t.text.replacingOccurrences(of: "realy", with: "really")
                    : t.text.replacingOccurrences(of: "thnik", with: "think")
            }
        }
        #expect(await task.value == .cancelled(quietly: true))
    }

    @Test func aChangeTheFieldAlreadyGotIsNotMadeAgain() async {
        let before = "i realy think so. "
        let change = RewriteEdit(range: 2..<7, original: "realy", replacement: "really", kind: .word)
        var guardian = RewriteEchoGuard()
        guardian.noteApplied([change], head: "", typed: "i really think so. ")
        let out = await run(sent(before), echo: guardian) { t in t.text.replacingOccurrences(of: "realy", with: "really") }
        #expect(applied(out, to: before) == before)
        #expect(report(out)?.changes == 1)
        #expect(report(out)?.echoesDropped == 1)
    }
}
