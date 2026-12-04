// A deadline that restarts whenever something arrives, with a hard cap on the whole run.
import Foundation
import Synchronization

enum IdleDeadline {
    /// Runs `body`, which calls `touch` whenever data arrives. Throws `.timeout` when nothing arrives
    /// for `idle` seconds or the whole run passes `total` seconds; cancels `body` then.
    static func run<T: Sendable>(idle: Double, total: Double,
                                 _ body: @escaping @Sendable (_ touch: @escaping @Sendable () -> Void) async throws -> T)
        async throws -> T {
        let clock = ContinuousClock()
        let start = clock.now
        let last = Mutex(start)
        let touch: @Sendable () -> Void = { last.withLock { $0 = clock.now } }
        return try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await body(touch) }
            group.addTask {
                while true {
                    let now = clock.now
                    let idleLeft = last.withLock { $0 } + .seconds(idle) - now
                    let totalLeft = start + .seconds(total) - now
                    let wait = min(idleLeft, totalLeft)
                    if wait <= .zero { throw EndpointError.timeout }
                    try await Task.sleep(for: wait)
                }
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else { throw EndpointError.badResponse }
            return value
        }
    }
}
