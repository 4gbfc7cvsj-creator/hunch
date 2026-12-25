import CoreGraphics
import Foundation
import ScreenCaptureKit
import Synchronization

/// ScreenCaptureKit's two calls with a time limit. Developers report that macOS sometimes never answers
/// them; without a limit one lost answer would end screen context, or caret finding, until a restart.
enum ScreenCapture {
    /// Reported slow answers took 5 to 6 seconds; normal ones take well under one.
    static let limit = Duration.seconds(8)

    static func content() async -> SCShareableContent? {
        await TimeLimit.run(limit) {
            (try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)).map(Unchecked.init)
        }?.value
    }

    static func image(_ filter: SCContentFilter, _ config: SCStreamConfiguration) async -> CGImage? {
        let input = Unchecked(value: (filter, config))
        return await TimeLimit.run(limit) {
            (try? await SCScreenshotManager.captureImage(contentFilter: input.value.0, configuration: input.value.1))
                .map(Unchecked.init)
        }?.value
    }

    /// Handed over once, never used from two places at a time.
    private struct Unchecked<T>: @unchecked Sendable { let value: T }
}

enum TimeLimit {
    /// `work`'s result, or nil once `limit` has passed. Work that never returns is left behind: a task
    /// group would wait for it.
    static func run<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async -> T?) async -> T? {
        let once = Once<T>()
        return await withCheckedContinuation { continuation in
            once.set(continuation)
            let timer = Task.detached {
                try? await Task.sleep(for: limit)
                if !Task.isCancelled { once.finish(nil) }
            }
            Task.detached {
                let result = await work()
                timer.cancel()
                once.finish(result)
            }
        }
    }

    private final class Once<T: Sendable>: Sendable {
        private let waiting = Mutex<CheckedContinuation<T?, Never>?>(nil)
        func set(_ continuation: CheckedContinuation<T?, Never>) { waiting.withLock { $0 = continuation } }
        func finish(_ result: T?) {
            let continuation = waiting.withLock { held in
                defer { held = nil }
                return held
            }
            continuation?.resume(returning: result)
        }
    }
}
