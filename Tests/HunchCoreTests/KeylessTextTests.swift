import HunchCore
import Testing

/// `#expect` can't call a mutating method on a variable.
private final class Watch {
    private var text = KeylessText()
    func noteKey(at now: ContinuousClock.Instant) { text.noteKey(at: now) }
    func isArriving(field: FieldID, before: String, after: String, at now: ContinuousClock.Instant) -> Bool {
        text.isArriving(field: field, before: before, after: after, at: now)
    }
}

@Suite struct KeylessTextTests {
    private let field = FieldID(pid: 7, elementHash: 1, generation: 1)
    private let start = ContinuousClock.now
    private func at(_ s: Double) -> ContinuousClock.Instant { start + .milliseconds(Int(s * 1000)) }

    @Test func typedTextIsNever() {
        let k = Watch()
        for (i, text) in ["S", "Se", "See", "See "].enumerated() {
            k.noteKey(at: at(Double(i)))
            #expect(!k.isArriving(field: field, before: text, after: "", at: at(Double(i) + 0.05)))
        }
        // A fix of autocorrect's own a moment after the last key.
        #expect(!k.isArriving(field: field, before: "Seen it ", after: "", at: at(4.5)))
    }

    @Test func dictatedTextIsUntilTheNextKey() {
        let k = Watch()
        k.noteKey(at: start)
        #expect(!k.isArriving(field: field, before: "Hi ", after: "", at: at(0.1)))
        #expect(k.isArriving(field: field, before: "Hi can we", after: "", at: at(8)))
        #expect(k.isArriving(field: field, before: "Hi can we", after: "", at: at(8.2)))       // read again
        #expect(k.isArriving(field: field, before: "Hi, can", after: "", at: at(8.5)))         // corrects itself
        #expect(k.isArriving(field: field, before: "Hi, can we move it", after: "", at: at(9)))
        k.noteKey(at: at(12))
        #expect(!k.isArriving(field: field, before: "Hi, can we move it ", after: "", at: at(12.1)))
    }

    @Test func whatHunchPutsInIsNot() {
        var text = KeylessText()
        text.noteKey(at: start)
        let typed = text.isArriving(field: field, before: "Hi ", after: "", at: at(0.1))
        // Hunch's own dictation, held for 10 s without a key; the read comes once it is in.
        text.noteOwnInsert(at: at(10))
        let dictated = text.isArriving(field: field, before: "Hi can we move it", after: "", at: at(10.3))
        #expect(!typed && !dictated)
    }

    @Test func movingAroundIsNot() {
        let k = Watch()
        #expect(!k.isArriving(field: field, before: "See you", after: " at the park", at: start))   // came to the field
        #expect(!k.isArriving(field: field, before: "See you at the", after: " park", at: at(9)))    // clicked further along
        #expect(!k.isArriving(field: field, before: "See", after: " you at the park", at: at(12)))   // and back
        #expect(!k.isArriving(field: field, before: "", after: "", at: at(20)))                      // sent with a click
        let other = FieldID(pid: 7, elementHash: 2, generation: 1)
        #expect(!k.isArriving(field: other, before: "A longer text here", after: "", at: at(30)))
    }
}
