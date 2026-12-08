// Copy decoding for the writer (dictation clean-up, polish, spoken transforms): on the real model,
// the same text as the plain greedy loop with its repetition penalty. Skipped when the dev models
// folder is absent.
import Foundation
import HunchCore
import HunchDecode
import HunchModels
import HunchPrompt
import Testing
@testable import HunchEngine
@testable import HunchLlama

private enum WriterCopyModel {
    static let name = "gemma-4-E4B-it.i1-Q5_K_M.gguf"
    static var present: Bool { DevModels.exists(name) }
}

@Suite(.serialized, .enabled(if: WriterCopyModel.present, "dev model not present"))
final class LocalWriterCopyModelTests {
    private let hold: ModelHold
    init() async { hold = await ModelHold() }

    static let transcripts = [
        "um so can you send me the the slides by thursday no wait friday",
        "okay done period ship it period",
        "thanks for sending the contract over i read it last night and it looks fine except for the payment terms",
        "我覺得這個版本比較好 可是顏色要再調一下",
    ]

    @Test func copyDecodingWritesWhatTheGreedyLoopWrites() async throws {
        let host = LlamaModelHost(profileDetector: DefaultModelProfileDetector())
        let options = RuntimeOptions(contextTokens: 4096, batchTokens: 512, gpuLayers: -1, loadMode: .mmap,
                                     fullSlidingWindowCache: true, maxSequences: 1, idleReleaseAfterSeconds: nil)
        _ = DevModels.noResidency
        await host.load(DevModels.entry(WriterCopyModel.name), options: options)
        guard case .ready(_, let profile) = await host.state() else {
            Issue.record("load failed")
            return
        }
        var id: UInt64 = 0
        for transcript in Self.transcripts {
            id += 1
            let cleanup = DictationCleanup(transcript: transcript, preset: .standard,
                                           context: DictationContext(spellings: [], languages: ["en", "zh-Hant-TW"]))
            let framed = DictationFramer().frame(cleanup, profile: profile, budget: 3000, counter: ApproximateTokenCounter())
            try await host.withSession(RequestID(id)) { session in
                let tokens = try session.tokenize(framed.segments, addBOS: profile.addsBOS)
                let cold = ReusePlan(action: .coldPrefill, tokensToDecode: tokens.count)
                _ = try session.syncPrompt(tokens, plan: cold)
                var plainStop: (LocalWriter.StopCause, Int)?
                let plain = try LocalWriter.decode(session, maxTokens: 200, stops: [], progress: { _ in },
                                                   finished: { plainStop = ($0, $1) })
                _ = try session.syncPrompt(tokens, plan: cold)
                let draft = try session.tokenize([PromptSegment(text: transcript, kind: .content, stability: .perKeystroke)],
                                                 addBOS: false)
                var copyStop: (LocalWriter.StopCause, Int)?
                let copied = try LocalWriter.decode(session, maxTokens: 200, stops: [], copying: draft, progress: { _ in },
                                                    finished: { copyStop = ($0, $1) })
                print("[writer-copy] \(copied)")
                #expect(plain == copied)
                #expect(plainStop?.1 == copyStop?.1)
            }
        }
    }
}
