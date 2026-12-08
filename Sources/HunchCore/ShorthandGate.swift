// "Allow chat shorthand" stands down in a formal conversation: where the setting leaves shorthand alone
// (Chats by default), a thread read as formal (`ThreadTone`) or the Formal style picked for the field
// makes autocorrect fix shorthand again, as in any other app. A picked style wins over the thread, as it
// does for suggestions (Casual picked in a formal thread keeps shorthand). The tone comes from the
// newest suggestion request; with none (Suggestions off) the setting applies as it is.
import Foundation

public enum ShorthandGate {
    public enum Outcome: Sendable, Equatable {
        /// Shorthand is left alone.
        case allowed
        /// The setting is off here: shorthand is fixed like any slip (no tone involved).
        case settingOff
        /// The setting is on, but the conversation reads formal.
        case formalThread
        /// The setting is on, but the Formal style is picked.
        case formalStyle

        public var leavesShorthand: Bool { self == .allowed }
    }

    /// `pickedStyleID`: the style picked for the field or conversation (`SuggestionStyle.id`), nil for none.
    /// Only the built-in Formal and Casual styles say anything about tone; other styles fall back to the thread.
    public static func decide(settingAllows: Bool, threadTone: ThreadTone?, pickedStyleID: String?) -> Outcome {
        guard settingAllows else { return .settingOff }
        switch pickedStyleID {
        case "formal": return .formalStyle
        case "casual": return .allowed
        default: return threadTone == .formal ? .formalThread : .allowed
        }
    }

    /// Whether the user's typing on a chat screen counts toward their shorthand habits (`ShorthandHabits`):
    /// everywhere but a conversation read as formal or with the Formal style picked. An unclear thread counts
    /// (most short chats have no clear tone). "Allow chat shorthand" plays no part: it only decides whether
    /// autocorrect corrects shorthand.
    public static func countsTyping(threadTone: ThreadTone?, pickedStyleID: String?) -> Bool {
        decide(settingAllows: true, threadTone: threadTone, pickedStyleID: pickedStyleID) == .allowed
    }

    /// Whether suggestions use the user's own chat shorthand (`ShorthandSwap`): "Use my chat shorthand" on, a
    /// chat screen, and the conversation clearly casual: read as casual, or the Casual style picked. An
    /// unclear thread gets no swaps. A suggestion feature only: "Allow chat shorthand" (autocorrect) plays no
    /// part.
    public static func suggestionsSwap(settingOn: Bool, isChat: Bool, threadTone: ThreadTone?,
                                       pickedStyleID: String?) -> Bool {
        guard settingOn, isChat else { return false }
        if pickedStyleID == "casual" { return true }
        return pickedStyleID != "formal" && threadTone == .casual
    }

    /// The console line when the tone turned shorthand off here; nil when it didn't.
    public static func consoleLine(_ outcome: Outcome) -> String? {
        switch outcome {
        case .formalThread: "Chat shorthand: corrected here (the conversation reads formal)"
        case .formalStyle: "Chat shorthand: corrected here (Formal style picked)"
        case .allowed, .settingOff: nil
        }
    }
}
