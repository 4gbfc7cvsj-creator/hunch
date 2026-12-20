import Foundation

/// What kind of message waits for my reply (2026-12-19, the user's design): one multiple-choice question
/// to the model before the replies, read as the chance of each letter at the answer's first token
/// (nothing generated, the same cost as `ReplyGate`'s yes/no question, which it replaces when on). "Nothing
/// to reply to" is the gate; the other kinds pick instructions for the replies (`instruction`).
/// Spec: docs/features/quick-replies-polish-results-20261219.md.
public enum ReplyKind: String, Sendable, CaseIterable, Codable {
    case nothing, yesNo, choice, openQuestion, request, statement

    /// The letter the question offers it under.
    public var letter: String {
        switch self {
        case .nothing: "A"
        case .yesNo: "B"
        case .choice: "C"
        case .openQuestion: "D"
        case .request: "E"
        case .statement: "F"
        }
    }

    /// Instructions for the replies to this kind of message (nil for `nothing`).
    public var instruction: String? {
        switch self {
        case .nothing: nil
        case .yesNo:
            "Their newest message is a yes/no question. Offer a yes answer and a no answer (and an in-between one only "
                + "if it really fits), each in my words, for example \"Yes, of course!\" and \"Sorry, I'm busy tonight\"."
        case .choice:
            "Their newest message asks me to pick one of the options it offers. Each reply picks a different option and "
                + "starts with that option's own words."
        case .openQuestion:
            "Their newest message is an open question. Each reply is a different real answer to it in my words. When "
                + "the answer depends on something not on screen, keep it general rather than inventing details."
        case .request:
            "Their newest message asks me to do or check something for them. Each reply is my answer to that request: "
                + "agreeing (\"Sure, will do\"), saying it's done (\"Done, it looks right\") or declining (\"Can't today, "
                + "tomorrow?\")."
        case .statement:
            "Their newest message tells me something; it asks nothing. Replies react to it: a fitting acknowledgment "
                + "(\"Feel better!\", \"Congrats!\", \"Looks good\") or a short follow-up question about it "
                + "(\"Oh no, need anything?\"). Never answer as if they had asked a question."
        }
    }

    /// On unless `HunchReplyKinds` is set to false.
    public static var enabled: Bool { UserDefaults.standard.object(forKey: "HunchReplyKinds") as? Bool ?? true }
    /// A kind's instructions are used only when the model gave it at least this share of the non-"nothing"
    /// chance; below it the replies get the general instructions.
    public static let sureShare = 0.6

    public static let question = """
        Below is text read off my screen by text recognition, ending at the empty box where I am about to type. \
        In a chat, lines starting with "Me:" are messages I sent and lines starting with "Them:" or a person's \
        name are the other side's. In an AI assistant app, the assistant's newest message is near the bottom, \
        above the app's status text.
        Look at the newest message the other side (or the assistant) sent, all of it. What does it call for from me?
        A. Nothing: my own message is the newest, the exchange is finished (thanks, ok, bye, a reaction), the \
        assistant is still working or only reports progress, or the screen is not a conversation.
        B. A yes/no question.
        C. Picking one of options it lists (in words, as buttons or as a list).
        D. An open question (what, when, where, how, which, why…).
        E. A request for me to do or check something (not them telling me they will do something).
        F. News or a statement that asks nothing.
        If it tells me something and then asks something, go by what it asks.
        Answer with one letter.
        """

    /// The prompt for an instruct model with these chat markers.
    public static func segments(screen: String, markers: ChatMarkers) -> [PromptSegment] {
        var out = [PromptSegment(text: markers.userOpen + question + "\n\nScreen:\n", kind: .control, stability: .stable),
                   PromptSegment(text: String(screen.suffix(ReplyGate.screenCharacters)), kind: .content, stability: .perKeystroke),
                   PromptSegment(text: markers.turnClose + markers.assistantOpen, kind: .control, stability: .perKeystroke)]
        if let off = markers.reasoningOff { out.append(PromptSegment(text: off, kind: .control, stability: .perKeystroke)) }
        return out
    }

    /// Each kind's chance (summing to 1) from first-token log-probabilities; `tokenText` gives each
    /// token's text. Nil when none of the letters is in the vocabulary.
    public static func chances(logProbs: [Float], tokenText: (Int) -> String) -> [ReplyKind: Double]? {
        let byLetter = Dictionary(uniqueKeysWithValues: allCases.map { ($0.letter, $0) })
        var mass: [ReplyKind: Double] = [:]
        for i in logProbs.indices {
            var t = tokenText(i).trimmingCharacters(in: .whitespaces)
            if t.hasSuffix(".") || t.hasSuffix(")") { t.removeLast() }
            guard let kind = byLetter[t] else { continue }
            mass[kind, default: 0] += Double(exp(logProbs[i]))
        }
        let total = mass.values.reduce(0, +)
        guard total > 0 else { return nil }
        return mass.mapValues { $0 / total }
    }

    /// The chance something waits for my reply (all but `nothing`), for the gate.
    public static func waitingChance(_ chances: [ReplyKind: Double]) -> Double { 1 - (chances[.nothing] ?? 0) }

    /// The kind whose instructions the replies get: the likeliest of the five reply kinds when it has at
    /// least `sureShare` of their chance; else nil (general instructions).
    public static func sure(_ chances: [ReplyKind: Double], share: Double = sureShare) -> ReplyKind? {
        let replying = chances.filter { $0.key != .nothing }
        let total = replying.values.reduce(0, +)
        guard total > 0, let best = replying.max(by: { $0.value < $1.value }), best.value / total >= share else { return nil }
        return best.key
    }
}
