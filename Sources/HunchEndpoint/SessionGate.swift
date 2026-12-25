import Synchronization

/// Lets requests use a URLSession until it is closed, and closes it only once the last of them has
/// ended: starting a task on an invalidated session raises an Objective-C exception, which ends the app.
final class SessionGate: Sendable {
    private struct State {
        var inUse = 0
        var isClosed = false
        /// Set while closing waits for requests to end.
        var onIdle: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())

    var isClosed: Bool { state.withLock { $0.isClosed } }

    /// Takes the session for one request; false once closed. Each true needs one `leave`.
    func enter() -> Bool {
        state.withLock {
            guard !$0.isClosed else { return false }
            $0.inUse += 1
            return true
        }
    }

    func leave() {
        let idle = state.withLock { s -> (@Sendable () -> Void)? in
            s.inUse -= 1
            guard s.inUse == 0 else { return nil }
            defer { s.onIdle = nil }
            return s.onIdle
        }
        idle?()
    }

    /// Refuses new requests, and runs `onIdle` once none is left (now, when none is). Only the first
    /// call counts.
    func close(onIdle: @escaping @Sendable () -> Void) {
        let now = state.withLock { s -> Bool in
            guard !s.isClosed else { return false }
            s.isClosed = true
            if s.inUse > 0 { s.onIdle = onIdle }
            return s.inUse == 0
        }
        if now { onIdle() }
    }
}
