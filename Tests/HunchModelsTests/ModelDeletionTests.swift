import Foundation
import Testing
import HunchCore
@testable import HunchModels

@Suite struct ModelDeletionTests {
    let a = ModelEntryID(relativePath: "small.gguf")
    let b = ModelEntryID(relativePath: "big.gguf")
    let c = ModelEntryID(relativePath: "rec.gguf")
    var installed: [ModelDeletion.Candidate] {
        [.init(id: a, byteSize: 1), .init(id: b, byteSize: 5), .init(id: c, byteSize: 3, isRecommended: true)]
    }

    @Test func fallbackPrefersRecommendedThenLargest() {
        #expect(ModelDeletion.fallback(deleting: a, among: installed) == c)
        #expect(ModelDeletion.fallback(deleting: c, among: installed) == b)
        let unusable: [ModelDeletion.Candidate] = [.init(id: a, byteSize: 1), .init(id: b, byteSize: 5, usable: false)]
        #expect(ModelDeletion.fallback(deleting: a, among: unusable) == nil)
    }

    @Test func modelNotInUseChangesNothing() {
        let d = ModelDeletion.decide(deleting: a, languageModel: b, writingModel: nil, usesWritingModel: false,
                                     efficiencyModel: nil, installed: installed)
        #expect(d == .allowed(.init()))
    }

    @Test func languageModelFallsBack() {
        let d = ModelDeletion.decide(deleting: b, languageModel: b, writingModel: nil, usesWritingModel: false,
                                     efficiencyModel: nil, installed: installed)
        #expect(d == .allowed(.init(languageModel: c)))
    }

    @Test func onlyLanguageModelIsBlocked() {
        let d = ModelDeletion.decide(deleting: a, languageModel: a, writingModel: nil, usesWritingModel: false,
                                     efficiencyModel: nil, installed: [.init(id: a, byteSize: 1)])
        guard case .blocked = d else { Issue.record("expected blocked"); return }
    }

    @Test func writingModelFallsBackOrTurnsOff() {
        let on = ModelDeletion.decide(deleting: a, languageModel: b, writingModel: a, usesWritingModel: true,
                                      efficiencyModel: nil, installed: installed)
        #expect(on == .allowed(.init(writingModel: c)))
        let alone = ModelDeletion.decide(deleting: a, languageModel: nil, writingModel: a, usesWritingModel: true,
                                         efficiencyModel: nil, installed: [.init(id: a, byteSize: 1)])
        #expect(alone == .allowed(.init(writingModelOff: true)))
        // Remembered but not in use: nothing to switch.
        let unused = ModelDeletion.decide(deleting: a, languageModel: b, writingModel: a, usesWritingModel: false,
                                          efficiencyModel: nil, installed: installed)
        #expect(unused == .allowed(.init()))
    }

    @Test func efficiencyPickGoesBackToAutomatic() {
        let d = ModelDeletion.decide(deleting: a, languageModel: b, writingModel: nil, usesWritingModel: false,
                                     efficiencyModel: "small.gguf", installed: installed)
        #expect(d == .allowed(.init(efficiencyToAutomatic: true)))
    }

    @Test func splitModelTakesAllItsParts() {
        let siblings = ["m-00001-of-00002.gguf", "m-00002-of-00002.gguf", "m-00001-of-00003.gguf", "other.gguf"]
        #expect(ModelDeletion.files(for: "m-00001-of-00002.gguf", siblings: siblings)
                == ["m-00001-of-00002.gguf", "m-00002-of-00002.gguf"])
        #expect(ModelDeletion.files(for: "other.gguf", siblings: siblings) == ["other.gguf"])
    }

    /// Review (job 53): the app passes the model actually in use; with two base models the other one is
    /// the fallback; the writing model only falls back to instruct models.
    @Test func baseModelsAndWritingPool() {
        let x = ModelEntryID(relativePath: "baseA.gguf"), y = ModelEntryID(relativePath: "baseB.gguf")
        let bases: [ModelDeletion.Candidate] = [.init(id: x, byteSize: 9), .init(id: y, byteSize: 2)]
        #expect(ModelDeletion.decide(deleting: x, languageModel: x, writingModel: nil, usesWritingModel: false,
                                     efficiencyModel: nil, installed: bases) == .allowed(.init(languageModel: y)))
        // Writing model a, Language Model the big base model: Write for me must not get the base model.
        let all = installed.filter { $0.id == a } + [.init(id: x, byteSize: 9)]
        let d = ModelDeletion.decide(deleting: a, languageModel: x, writingModel: a, usesWritingModel: true,
                                     efficiencyModel: nil, installed: all, writingCandidates: installed.filter { $0.id == a })
        #expect(d == .allowed(.init(writingModelOff: true)))
        // An endpoint in use (no local Language Model): deleting the only local model isn't blocked.
        #expect(ModelDeletion.decide(deleting: a, languageModel: nil, writingModel: nil, usesWritingModel: false,
                                     efficiencyModel: nil, installed: [.init(id: a, byteSize: 1)]) == .allowed(.init()))
    }

    @Test func splitEdgeCases() {
        // Mixed case, a different total, and an incomplete set: only the same set's parts.
        let siblings = ["M-00001-of-00003.gguf", "m-00002-of-00003.gguf", "m-00001-of-00002.gguf", "m-00003-of-00002.gguf"]
        #expect(ModelDeletion.files(for: "M-00001-of-00003.gguf", siblings: siblings)
                == ["M-00001-of-00003.gguf", "m-00002-of-00003.gguf"])
    }

    @Test func pickerOrder() {
        let items = DynamicPickerItems.items(installed: ["x.gguf", "y.gguf"],
                                             recommended: [(fileName: "y.gguf", progress: nil),
                                                           (fileName: "z.gguf", progress: 0.4)],
                                             canAddFiles: true)
        #expect(items == [.installed("x.gguf"), .installed("y.gguf"), .download(fileName: "z.gguf", progress: 0.4),
                          .addFile, .huggingFace])
        let speech = DynamicPickerItems.items(installed: [], recommended: [(fileName: "w.bin", progress: nil)],
                                              canAddFiles: true, huggingFace: false)
        #expect(speech == [.download(fileName: "w.bin", progress: nil), .addFile])
        #expect(DynamicPickerItems.items(installed: ["x"], recommended: [], canAddFiles: false) == [.installed("x")])
    }
}
