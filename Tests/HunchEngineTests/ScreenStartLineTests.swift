import Testing
@testable import HunchEngine

@Suite struct ScreenStartLineTests {
    @Test func findsTheFirstWholeLineInTheBlock() {
        let content = "a1 a2\nb1 b2\nc1 c2"
        // The framed block carries its heading glued to the first kept line.
        #expect(LocalCompletionEngine.screenStartLine(content: content, framed: "Screen:\nb1 b2\nc1 c2\n") == "b1 b2")
        #expect(LocalCompletionEngine.screenStartLine(content: content, framed: "Screen: a1 a2\nb1 b2\nc1 c2") == "a1 a2")
        // A mid-line cut (today's window): no whole line from there, so the next line.
        #expect(LocalCompletionEngine.screenStartLine(content: content, framed: "Screen: b2\nc1 c2") == "c1 c2")
        #expect(LocalCompletionEngine.screenStartLine(content: content, framed: nil) == nil)
    }

    @Test func memoryIsBounded() {
        let m = ScreenStartMemory()
        for k in 0..<ScreenStartMemory.capacity { m.set("l\(k)", for: k) }
        #expect(m.start(for: 3) == "l3")
        m.set("new", for: 9999)
        #expect(m.start(for: 3) == nil)
        #expect(m.start(for: 9999) == "new")
    }
}
