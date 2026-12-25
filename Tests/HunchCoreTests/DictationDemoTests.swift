@testable import HunchCore
import Testing

@Suite struct DictationDemoTests {
    @Test func liveWordsComeInPhraseByPhraseAndAreAllThereWhenDictationStops() {
        #expect(DictationDemo.frame(at: 1.5).live.isEmpty)
        #expect(DictationDemo.frame(at: 3).live == DictationDemo.phrases[0])
        #expect(DictationDemo.frame(at: DictationDemo.stop).live == DictationDemo.phrases.joined())
    }

    @Test func theVoiceIsSilentBetweenPhrasesAndAfterStop() {
        #expect(DictationDemo.frame(at: 1.6).level > 0.1)
        #expect(DictationDemo.frame(at: 2.6).level == 0)
        #expect(DictationDemo.frame(at: DictationDemo.stop + 0.5).level == 0)
        for t in stride(from: 0, to: DictationDemo.length, by: 0.05) {
            #expect((0...1).contains(DictationDemo.frame(at: t).level))
        }
    }

    @Test func theCleanedTextReplacesTheLiveWordsAndTheLoopStartsAgain() {
        #expect(DictationDemo.frame(at: DictationDemo.stop + 1).phase == .processing)
        let done = DictationDemo.frame(at: DictationDemo.inserted + 1)
        #expect(done.phase == .inserted && done.liveOpacity == 0 && done.textOpacity == 1)
        #expect(DictationDemo.frame(at: DictationDemo.length + 0.1) == DictationDemo.frame(at: 0.1))
    }
}
