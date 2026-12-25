import Testing
@testable import HunchCore

@Suite struct ReplyKindTests {
    @Test func chancesReadTheLettersAndPickASureKind() {
        let texts = ["A", " B", "C.", "D", "E", "F", "hello"]
        let lp: [Float] = [-3, -0.2, -4, -5, -5, -3, -1]
        let c = ReplyKind.chances(logProbs: lp) { texts[$0] }!
        #expect(abs(c.values.reduce(0, +) - 1) < 1e-9)
        #expect(ReplyKind.sure(c) == .yesNo)
        #expect(ReplyKind.waitingChance(c) > 0.9)
        // Two kinds close together: no kind instructions.
        let even = ReplyKind.chances(logProbs: [-5, -0.7, -0.7, -9, -9, -9, -9]) { texts[$0] }!
        #expect(ReplyKind.sure(even) == nil)
        #expect(ReplyKind.chances(logProbs: [0]) { _ in "x" } == nil)
    }

    @Test func everyReplyKindHasInstructionsAndChoicesKeepLongOptions() {
        for k in ReplyKind.allCases where k != .nothing { #expect(k.instruction != nil) }
        let c = ReplyLengthCurve.standard
        #expect(c.forKind(.choice).endBonus(words: 8) == 0)
        #expect(c.forKind(.yesNo).endBonus(words: 8) > 0)
    }

    @Test func otherSideInProgressReadsActivityLinesNotMessages() {
        for busy in ["Them: let me build it\n••• Whirring", "Done.\n* Accomplishing 1m 47s\ncontext 12%",
                     "Effecting 5m 16s", "Thinking…", "Working...", "•• 14s • 1.4K tokens\ncontext 12%",
                     "Alex: lol\nAlex is typing...", "* Whirring… (esc to interrupt)", "✻ Whirring", "• Osmosing",
                     "• Running a command 1m 54s ›"] {
            #expect(ReplyGate.otherSideInProgress(busy), "\(busy)")
        }
        for idle in ["Them: Morning", "Them: Nothing", "Want me to add it as a setting?\ncontext 12%",
                     "Them: I was thinking about it", "Me: ••• Whirring", "Them: are you coming?\n5:05 PM",
                     // Lists and ordinary messages with an "-ing" word.
                     "What's next:\n- Testing the build\n- Meeting at 5", "• Adding a test\n• Running it twice", "🎉 Amazing news!",
                     "Interesting... what do you think?", "“Nothing much, you?", "Morning…",
                     "Them: my boss is typing up the contract, can you check it?"] {
            #expect(!ReplyGate.otherSideInProgress(idle), "\(idle)")
        }
        // Only the bottom lines count: an old activity line further up is history.
        #expect(!ReplyGate.otherSideInProgress("Thinking…\n1\n2\n3\n4\n5\nThem: ok?"))
    }
}
