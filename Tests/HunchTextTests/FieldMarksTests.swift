import Foundation
import Testing
@testable import HunchText

/// The reread against a host that rewrites marks (TextEdit's Smart Quotes and Smart Dashes): a
/// difference of style is no change, and real fixes go in in the field's style.
struct FieldMarksTests {
    private func run(_ typed: String, _ revised: String, options: RewriteOptions = .init()) -> (String, FieldRewrite.Result) {
        let target = RewriteTarget.find(before: typed, finished: true)!
        let result = FieldRewrite.edits(target: target, revised: revised, options: options)
        return (FieldRewrite.apply(result.edits, to: typed), result)
    }

    @Test func styleOfAField() {
        #expect(FieldMarks.of("I’m sure it’s fine").apostrophe == "’")
        #expect(FieldMarks.of("I'm sure it's fine").apostrophe == "'")
        #expect(FieldMarks.of("no marks at all").apostrophe == "'")
        #expect(FieldMarks.of("she said “hi”").curlyDoubles)
        #expect(!FieldMarks.of("she said \"hi\"").curlyDoubles)
        #expect(FieldMarks.of("wait — what").emDash)
        #expect(!FieldMarks.of("wait -- what").emDash)
    }

    @Test func restylesAWord() {
        let curly = FieldMarks(apostrophe: "’", curlyDoubles: true, emDash: true)
        #expect(curly.restyled("I'm") == "I’m")
        #expect(curly.restyled("y'all") == "y’all")
        #expect(curly.restyled("'so'") == "‘so’")
        #expect(curly.restyled("\"hi\"") == "“hi”")
        #expect(curly.restyled("now--then") == "now—then")
        let straight = FieldMarks()
        #expect(straight.restyled("I’m") == "I'm")
        #expect(straight.restyled("“hi”") == "\"hi\"")
        #expect(straight.restyled("now—then") == "now--then")
    }

    /// Finding 3 (TextEdit, 2026-12-12): the model's straight apostrophe against the field's curly one
    /// retyped the stretch at every pause.
    @Test func curlyApostropheAgainstStraightIsNoChange() {
        for (typed, revised) in [
            ("idk tbh np lol I’m gonna grab food fr ya know", "idk tbh np lol I'm gonna grab food fr ya know"),
            ("so we y’all ordered bao", "so we y'all ordered bao"),
            ("I'm gonna grab food", "I’m gonna grab food"),
        ] {
            let (out, r) = run(typed, revised)
            #expect(out == typed)
            #expect(r.edits.isEmpty)
        }
    }

    @Test func realFixKeepsTheFieldsCurlyStyle() {
        // "dont" in a field of curly apostrophes: the fix writes ’, which the host leaves alone.
        #expect(run("I’m sure we dont need it", "I'm sure we don't need it").0 == "I’m sure we don’t need it")
        // A spelling fix next to a curly word leaves that word as the field has it.
        #expect(run("I’m realy sure", "I'm really sure").0 == "I’m really sure")
        // A straight field keeps straight apostrophes even when the model writes curly ones.
        #expect(run("I'm sure we dont need it", "I’m sure we don’t need it").0 == "I'm sure we don't need it")
    }

    @Test func doubleQuotesAndDashes() {
        var quotes = RewriteOptions()
        quotes.leavesQuotes = false
        #expect(run("she said “hi” to me", "she said \"hi\" to me", options: quotes).1.edits.isEmpty)
        #expect(run("wait — I forgot", "wait -- I forgot").1.edits.isEmpty)
        #expect(run("wait -- I forgot", "wait — I forgot").1.edits.isEmpty)
        #expect(run("now—then we go", "now--then we go").1.edits.isEmpty)
        // A real fix beside a dash keeps the field's dash.
        #expect(run("wait — I forgto the keys", "wait -- I forgot the keys").0 == "wait — I forgot the keys")
        #expect(run("the end… or not relly", "the end... or not really").0 == "the end… or not really")
    }
}

/// The loop guard: whatever the host turns back, the reread never makes the same change twice.
struct RewriteEchoGuardTests {
    private func edit(_ at: Int, _ original: String, _ replacement: String) -> RewriteEdit {
        RewriteEdit(range: at..<(at + original.utf16.count), original: original, replacement: replacement, kind: .word)
    }

    @Test func sameChangeAtTheSamePlaceIsMadeOnce() {
        var g = RewriteEchoGuard()
        let e = edit(10, "teh", "the")
        #expect(g.allows(e))
        g.noteApplied([e], head: "abc def gh", typed: "the cat")
        // The field went back where nothing could be lined up (the text before it changed too):
        // the change itself is still never made again there.
        g.noteRead("xyz teh cat")
        #expect(!g.allows(e))
        // The same fix of the same word somewhere else still goes in.
        #expect(g.allows(edit(30, "teh", "the")))
        // Not so a host form put back: the host turns it wherever it is.
        var h = RewriteEchoGuard()
        h.noteApplied([edit(10, "I’m", "I'm")], head: "abc def gh", typed: "I'm here")
        h.noteRead("abc def ghI’m here")
        #expect(!h.allows(edit(30, "I’m", "I'm")))
    }

    @Test func hostFormTurnedBackIsBlockedAnywhere() {
        var g = RewriteEchoGuard()
        // The pass typed "now--then ok"; the host made it "now—then ok".
        g.noteApplied([edit(4, "nwo", "now--then")], head: "so, ", typed: "now--then ok")
        g.noteRead("so, now—then ok and more")
        #expect(!g.allows(edit(4, "now—then", "now--then")))
        #expect(!g.allows(edit(4, "now—then ok", "now--then ok")))
        // A change that also fixes another word is a real change.
        #expect(g.allows(edit(4, "now—then oj", "now--then ok")))
        // Unrelated changes go in.
        #expect(g.allows(edit(20, "teh", "the")))
    }

    @Test func fieldNotLikeThePassLeftItTeachesNothing() {
        var g = RewriteEchoGuard()
        g.noteApplied([edit(0, "teh", "the")], head: "", typed: "the cat sat")
        // The text before the stretch changed (the writer edited it): nothing learned about the host.
        g.noteRead("Hi the cat sat")
        #expect(g.allows(edit(3, "the", "teh")))
    }

    /// The whole loop of finding 3 with a host that turns every straight apostrophe curly, driven
    /// through the reread: with a model that always answers straight, nothing is retyped twice.
    @Test func noLoopAgainstSmartQuotes() {
        func smartQuotes(_ s: String) -> String { s.replacingOccurrences(of: "'", with: "’") }
        var field = smartQuotes("so we y'all ordered bao and I'm hungry")
        var g = RewriteEchoGuard()
        var retypes = 0
        for _ in 0..<10 {
            g.noteRead(field)
            let target = RewriteTarget.find(before: field, finished: true)!
            let model = target.text.replacingOccurrences(of: "’", with: "'")
            let edits = FieldRewrite.edits(target: target, revised: model).edits.filter(g.allows)
            guard let first = edits.first else { continue }
            let after = FieldRewrite.apply(edits, to: field)
            let head = String(field.prefix(first.range.lowerBound))
            g.noteApplied(edits, head: head, typed: String(after.dropFirst(head.count)))
            field = smartQuotes(after)
            retypes += 1
        }
        #expect(retypes == 0)
    }

    /// A host substitution nothing foresees (it capitalizes every "monday"), with a model that keeps
    /// asking for lowercase: at most one retype, then the guard holds.
    @Test func noLoopAgainstAnUnknownSubstitution() {
        func host(_ s: String) -> String { s.replacingOccurrences(of: "monday", with: "Monday") }
        var field = "see you on Monday then"
        var g = RewriteEchoGuard()
        var retypes = 0
        for _ in 0..<10 {
            g.noteRead(field)
            let edits = [RewriteEdit(range: 11..<17, original: "Monday", replacement: "monday", kind: .capital)].filter(g.allows)
            guard let first = edits.first else { continue }
            let after = FieldRewrite.apply(edits, to: field)
            let head = String(field.prefix(first.range.lowerBound))
            g.noteApplied(edits, head: head, typed: String(after.dropFirst(head.count)))
            field = host(after)
            retypes += 1
        }
        #expect(retypes == 1)
    }
}
