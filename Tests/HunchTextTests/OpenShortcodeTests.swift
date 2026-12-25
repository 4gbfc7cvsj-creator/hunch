import Foundation
import Testing
@testable import HunchText

struct OpenShortcodeTests {
    @Test(arguments: [":smile", "nice :smi", "(:thumbs", "ok :+1", "see /tom", "/sig", "好 ：微笑"])
    func open(_ text: String) { #expect(OpenShortcode.isOpen(before: text)) }

    @Test(arguments: ["", "and ", ":smile ", ":smile:", "thanks :)", "ha :D", "ha :p", "at 10:30pm", "note:this", "at :30",
                      "and/or", "1/2", "a /", "https://example.com", "std::vector"])
    func notOpen(_ text: String) { #expect(!OpenShortcode.isOpen(before: text)) }

    /// Why the reread waits: the model's copy without "and" gets past the guard, since a stray short word
    /// may be dropped (seen in the 1.1.1 hand test).
    @Test func theGuardAloneLetsTheWordGo() throws {
        let before = "She said \"the adress is here\" and :smile"
        let target = try #require(RewriteTarget.find(before: before))
        let edits = FieldRewrite.edits(target: target, revised: "She said \"the adress is here\" :smile").edits
        #expect(edits.map(\.original).contains { $0.contains("and") })
        #expect(FieldRewrite.apply(edits, to: before) == "She said \"the adress is here\" :smile")
        #expect(OpenShortcode.isOpen(before: before))
    }
}
