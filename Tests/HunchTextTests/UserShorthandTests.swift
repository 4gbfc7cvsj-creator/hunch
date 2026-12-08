import Foundation
import Testing
@testable import HunchText

/// Shorthand the user added (Learned data → Chat shorthand) is left alone like the built-in lists, only
/// where chat shorthand is allowed.
@Suite(.serialized) struct UserShorthandTests {
    private func run(_ typed: String, _ revised: String, leaves: Bool) -> String {
        var o = RewriteOptions()
        o.fixesCapitals = false
        o.fixesPunctuation = false
        o.leavesShorthand = leaves
        let target = RewriteTarget.find(before: typed, finished: true)!
        return FieldRewrite.apply(FieldRewrite.edits(target: target, revised: revised, options: o).edits, to: typed)
    }

    @Test func userShorthandIsLeftAloneWhereShorthandIsAllowed() {
        defer { ChatShorthand.setUserWords([]) }
        #expect(!ChatShorthand.contains("mte"))
        #expect(run("see you later mte", "see you later mate", leaves: true) == "see you later mate")
        ChatShorthand.setUserWords(["MTE"])
        #expect(ChatShorthand.contains("mte") && ChatShorthand.contains("Mte"))
        #expect(!ChatShorthand.isClear("mte"))
        #expect(run("see you later mte", "see you later mate", leaves: true) == "see you later mte")
        #expect(run("see you later mte", "see you later mate", leaves: false) == "see you later mate")
    }
}
