// How the user writes their chat messages, for dictation in a chat: whether sentences start with a
// capital, whether a message ends with a period, and whether "!" is theirs. Learned from what they type
// in chats (`ChatHabits` in HunchHistory); each habit is today's casual rule (lowercase, no period,
// no "!") until enough of it is seen.
import Foundation

public struct ChatStyle: Sendable, Equatable {
    /// Sentences start with a capital letter (names keep theirs too).
    public var capitals: Bool
    /// Sentences end with a period, the last one too.
    public var periods: Bool
    /// Exclamation marks are fine where the speaker sounds excited.
    public var exclamations: Bool

    public init(capitals: Bool, periods: Bool, exclamations: Bool) {
        self.capitals = capitals
        self.periods = periods
        self.exclamations = exclamations
    }

    /// The fixed chat style from before habits were learned: all lowercase, no periods, no "!".
    public static let casual = ChatStyle(capitals: false, periods: false, exclamations: false)
}
