import Foundation
import HunchCore
import Testing
@testable import HunchEngine
@testable import HunchLlama

/// A host whose jobs go through the real latest-wins executor, as on a loaded model.
private final class ExecutorHost: ModelHosting, @unchecked Sendable {
    let executor = GenerationExecutor()
    let session: ScriptedWriteSession
    init(_ session: ScriptedWriteSession) { self.session = session }
    deinit { executor.shutdown() }
    func state() async -> ModelLoadState { .ready(ModelEntryID(relativePath: "fake-it.gguf"), instructProfile) }
    func states() -> AsyncStream<ModelLoadState> { AsyncStream { $0.finish() } }
    func load(_ entry: ModelEntry, options: RuntimeOptions) async {}
    func unload() async {}
    func withSession<T: Sendable>(_ id: RequestID,
                                  _ body: @escaping @Sendable (any LanguageModelSession) throws -> T) async throws -> T {
        let session = self.session
        return try await executor.submit(id) { try body(session) }
    }
    func cancel(olderThan id: RequestID) { executor.cancel(olderThan: id) }
}

/// The separate writing model's host outlives the writers, one per draft (review 8, E1).
@Suite struct LocalWriterOwnHostTests {
    private let request = WriteRequest(id: RequestID(1), mode: .write, source: "say yes to friday", shape: .email,
                                       context: PromptInput(before: ""))

    @Test func aNewWriterWorksAfterOneThatMadeSeveralRequests() async throws {
        let host = ExecutorHost(ScriptedWriteSession("Friday works for me."))
        func writer() -> LocalWriter { LocalWriter(host: host, promptTokenBudget: 4000, maxTokens: 500) }
        // A quick reply: the checks, then the replies.
        let replies = writer()
        for _ in 0..<3 { _ = try await replies.write(request) { _ in } }
        for _ in 0..<3 {
            let text = try await writer().write(request) { _ in }
            #expect(text == "Friday works for me.")
        }
    }

    @Test func aNewWriterDoesNotCancelAnotherOnesDraft() async throws {
        let host = ExecutorHost(ScriptedWriteSession("Friday works for me."))
        let (started, starting) = AsyncStream.makeStream(of: Void.self)
        // A draft that is running, on the id a writer uses.
        let draft = Task {
            try await host.executor.submit(LocalWriter.ownHostID) { () -> Bool in
                starting.finish()
                Thread.sleep(forTimeInterval: 0.2)
                return host.executor.isCancellationRequested
            }
        }
        for await _ in started {}
        let text = try await LocalWriter(host: host, promptTokenBudget: 4000, maxTokens: 500).write(request) { _ in }
        #expect(text == "Friday works for me.")
        #expect(try await draft.value == false)
    }
}
