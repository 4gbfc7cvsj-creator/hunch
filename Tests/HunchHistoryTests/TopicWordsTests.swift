import Foundation
import Testing
@testable import HunchHistory

private let sentences = [
    "Riley will send the contract renewal on Monday.",
    "The contract with Riley needs a signature.",
    "Lunch near the harbor was great.",
    "Rileys is a different word than the name.",
]

@Test func topicWordsAreSearchedOnceForTheSameSentences() {
    let topics = TopicWords()
    let first = topics.words(with: "Riley", in: sentences)
    #expect(first.contains("contract") && first.contains("signature"))
    #expect(!first.contains("riley") && !first.contains("harbor") && !first.contains("different"))
    #expect(topics.words(with: "Riley", in: sentences) == first)
    #expect(topics.searches == 1)
}

@Test func topicWordsAreSearchedAgainWhenASentenceIsAdded() {
    let topics = TopicWords()
    _ = topics.words(with: "Riley", in: sentences)
    let more = topics.words(with: "Riley", in: sentences + ["Riley moved the warehouse audit."])
    #expect(more.contains("warehouse"))
    #expect(topics.searches == 2)
    // The first list is still known.
    #expect(!topics.words(with: "Riley", in: sentences).contains("warehouse"))
    #expect(topics.searches == 2)
}

@Test func topicWordsForgetOldLists() {
    let topics = TopicWords()
    for n in 0...TopicWords.maxLists { _ = topics.words(with: "Riley", in: sentences + ["Note \(n)."]) }
    _ = topics.words(with: "Riley", in: sentences + ["Note 0."])
    #expect(topics.searches == TopicWords.maxLists + 2)
}

@Test func picksAreTheSameWithKeptTopicWords() {
    let words = ["Riley", "harbor", "contract", "lunch"].map {
        VocabularyGate.Candidate(text: $0, weight: 1, contexts: ["tell": 1])
    }
    let topics = TopicWords()
    for before in ["Please tell ", "The contract renewal needs a ", "The contract renewal goes to Ri", "Great lunch near ", ""] {
        for screen in [nil, "contract signature on Monday", "harbor view"] as [String?] {
            let fresh = VocabularyGate.select(words, sentences: sentences, before: before, screen: screen)
            let kept = VocabularyGate.select(words, sentences: sentences, before: before, screen: screen, topics: topics)
            #expect(fresh == kept)
        }
    }
    #expect(topics.searches <= words.count)
}
