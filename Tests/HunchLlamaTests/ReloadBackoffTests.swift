import Foundation
import HunchCore
import Testing
@testable import HunchLlama

@Suite struct ReloadBackoffTests {
    @Test func theWaitGrowsToAMinute() {
        var backoff = ReloadBackoff()
        let now = ContinuousClock.now
        #expect(backoff.blocking(at: now) == nil)
        for wait in [5, 10, 20, 40, 60, 60] {
            backoff.failed(LlamaError.loadFailed("gone"), at: now)
            #expect(backoff.blocking(at: now + .seconds(wait) - .milliseconds(1)) as? LlamaError == .loadFailed("gone"))
            #expect(backoff.blocking(at: now + .seconds(wait)) == nil)
        }
    }

    /// Requests after a failed load get its error; none of them loads again.
    @Test func requestsAfterAFailureDoNotLoadAgain() async {
        let host = LlamaModelHost()
        let states = host.states()
        let entry = ModelEntry(id: ModelEntryID(relativePath: "none.gguf"), url: URL(fileURLWithPath: "/nonexistent/none.gguf"),
                               byteSize: 0, modified: Date(), validity: .valid, summary: nil)
        await host.load(entry, options: RuntimeOptions())
        for id in 1...5 {
            await #expect(throws: LlamaError.self) { try await host.withSession(RequestID(UInt64(id))) { _ in } }
        }
        await host.unload()
        var loads = 0
        for await state in states {
            if case .loading(_, let progress) = state, progress == 0 { loads += 1 }
            if case .unloaded = state, loads > 0 { break }
        }
        #expect(loads == 1)
    }
}
