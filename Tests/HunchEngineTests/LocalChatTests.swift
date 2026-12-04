import Foundation
import HunchCore
import Testing
@testable import HunchEngine

@Suite struct LocalChatTests {
    private let markers = ChatMarkers(userOpen: "<u>", turnClose: "</t>", assistantOpen: "<a>", reasoningOff: "<nothink>")

    private func text(_ segments: [PromptSegment]) -> String { segments.map(\.text).joined() }

    @Test func turnsInTheModelsMarkersNothingAdded() {
        let segments = LocalWriter.chatSegments([ChatTurn(.user, "hi"), ChatTurn(.assistant, "hello"),
                                                 ChatTurn(.user, "again")],
                                                markers: markers, budget: 1000, counter: ApproximateTokenCounter())
        #expect(text(segments) == "<u>hi</t><a>hello</t><u>again</t><a><nothink>")
        // The user's words are never parsed for special tokens.
        #expect(segments.filter { $0.kind == .content }.map(\.text) == ["hi", "hello", "again"])
    }

    @Test func oldestTurnsDropFirstAndTheConversationOpensWithTheUser() {
        let long = String(repeating: "x", count: 300)
        let segments = LocalWriter.chatSegments([ChatTurn(.user, long), ChatTurn(.assistant, long),
                                                 ChatTurn(.user, "newest")],
                                                markers: markers, budget: 120, counter: ApproximateTokenCounter())
        #expect(text(segments) == "<u>newest</t><a><nothink>")
    }
}
