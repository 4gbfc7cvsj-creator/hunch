import Foundation
import HunchCore
import Synchronization
import Testing
@testable import HunchEndpoint

/// The URLSession is invalidated only once no request can still start a task on it (review 8, E2).
@Suite struct SessionGateTests {
    @Test func closesAtOnceWhenIdle() {
        let gate = SessionGate(), closed = Mutex(0)
        gate.close { closed.withLock { $0 += 1 } }
        #expect(closed.withLock { $0 } == 1)
        #expect(gate.isClosed && !gate.enter())
    }

    @Test func waitsForTheLastRequestAndRefusesNewOnes() {
        let gate = SessionGate(), closed = Mutex(0)
        #expect(gate.enter() && gate.enter())
        gate.close { closed.withLock { $0 += 1 } }
        #expect(!gate.enter())
        gate.leave()
        #expect(closed.withLock { $0 } == 0)
        gate.leave()
        #expect(closed.withLock { $0 } == 1)
        gate.close { closed.withLock { $0 += 1 } }
        #expect(closed.withLock { $0 } == 1)
    }

    /// Shutting down at any moment of a draft ends the draft and never the process.
    @Test func shutdownDuringWritesNeverCrashes() async {
        for i in 0..<200 {
            let id = "g-" + UUID().uuidString
            stubState.behaviors.withLock { $0[id] = StubBehavior(chunks: sse(["Hi", " there"], chat: true)) }
            let engine = makeEngine(id: id, api: .chatCompletions)
            let request = WriteRequest(id: RequestID(1), mode: .write, source: "say hi", shape: .message,
                                       context: PromptInput(before: ""))
            let draft = Task { try? await engine.write(request) { _ in } }
            if i % 2 == 0 { try? await Task.sleep(for: .microseconds(i * 5)) }
            engine.shutdown()
            _ = await draft.value
            await #expect(throws: CancellationError.self) { try await engine.write(request) { _ in } }
        }
    }
}
