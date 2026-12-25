import CryptoKit
import Foundation
import HunchCore
import Testing
@testable import HunchHistory

@Suite struct DamagedHistoryTests {
    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("damaged-\(UUID().uuidString)").appendingPathComponent("history.bin")
    private var folder: URL { url.deletingLastPathComponent() }

    private func copies() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.contains(".unreadable-") }
    }

    private func model() -> VocabularyModel {
        var m = VocabularyModel()
        for word in ["Zorblax", "Quuxley"] {
            for i in 0..<4 {
                m.apply(LearningEvent(field: FieldID(pid: 1, elementHash: i, generation: 1),
                                      kind: .confirmed(words: [WordScore(text: word, logProb: -6)], context: [])),
                        now: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 86_400))
            }
        }
        return m
    }

    /// Writes `model` with its JSON changed by `edit`, encrypted as the store does.
    private func write(key: SymmetricKey, _ edit: (inout [String: Any]) -> Void) throws {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(model())) as? [String: Any])
        edit(&json)
        let magic = Data("HNH1".utf8)
        let box = try AES.GCM.seal(JSONSerialization.data(withJSONObject: json), using: key, authenticating: magic)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try (magic + #require(box.combined)).write(to: url)
    }

    @Test func oneBadRecordCostsOnlyItselfAndACopySurvivesTheNextSave() async throws {
        let key = SymmetricKey(size: .bits256)
        try write(key: key) { json in
            var entries = json["entries"] as? [String: Any] ?? [:]
            entries["broken"] = ["text": 3]
            json["entries"] = entries
            json["slips"] = "not a dictionary"
        }
        let before = try Data(contentsOf: url)
        let store = EncryptedHistoryStore(url: url, keys: InMemoryKeyProvider(key: key))
        let read = store.loadResult()
        #expect(read.state == .loadedPartly)
        #expect(read.model.entries.count == model().entries.count)
        #expect(!read.model.entries.isEmpty)

        let service = HistoryService(store: store)
        await service.load()
        #expect(copies().count == 1)
        try store.save(read.model)
        #expect(store.loadResult().state == .loaded)
        #expect(try Data(contentsOf: folder.appendingPathComponent(copies()[0])) == before)

        try await service.deleteAll()
        #expect(copies().isEmpty)
    }

    @Test func aCorruptFileIsCopiedOnlyWhileItsKeyExists() async throws {
        let key = SymmetricKey(size: .bits256)
        try write(key: key) { _ in }
        var bytes = try Data(contentsOf: url)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: url)
        await HistoryService(store: EncryptedHistoryStore(url: url, keys: InMemoryKeyProvider())).load()
        #expect(copies().isEmpty)
        await HistoryService(store: EncryptedHistoryStore(url: url, keys: InMemoryKeyProvider(key: key))).load()
        #expect(copies().count == 1)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func aDamagedKeyIsToldApartAndDeleteAllRecovers() async throws {
        let keys = FileKeyProvider(url: folder.appendingPathComponent("history.key"), legacy: nil)
        let store = EncryptedHistoryStore(url: url, keys: keys)
        try store.save(model())
        try Data([1, 2, 3]).write(to: keys.url)
        #expect(store.loadResult().state == .readOnlyKeyDamaged)
        #expect(store.loadResult().state.isReadOnly)
        let service = HistoryService(store: store)
        await service.load()
        try await service.deleteAll()
        try store.save(model())
        #expect(store.loadResult().state == .loaded)
        try? FileManager.default.removeItem(at: folder)
    }
}
