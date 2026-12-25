/// Where the time goes between the dictation's stop (the shortcut) and the live words being gone, for
/// one perf.log line per dictation (docs/features/dictation-live-words.md). Times are seconds on one
/// monotonic clock (system uptime); each step is kept once, the first time it is marked.
public struct DictationFinishTiming: Sendable, Equatable {
    public enum Step: String, Sendable, CaseIterable {
        /// The last phrase's Whisper text is in (live words closed).
        case heard
        /// The final text is ready (cleanup done).
        case clean
        /// A read of the field to paste into came back.
        case read
        /// The paste was sent.
        case paste
        /// The live words began to fade.
        case fade
        /// A read of the field showed the pasted text.
        case seen
        /// The run ended: the ridge and pill went.
        case done
    }

    public let stop: Double
    public private(set) var marks: [Step: Double] = [:]
    /// How long the field read waited, and whether a read taken since the stop was already there.
    public var readWaitMs: Int?
    public var readWasFresh: Bool?
    /// The planned fade length, so the line can say when the box was gone.
    public var fadeSeconds: Double

    public init(stop: Double, fadeSeconds: Double) {
        self.stop = stop
        self.fadeSeconds = fadeSeconds
    }

    public mutating func mark(_ step: Step, at time: Double) {
        if marks[step] == nil { marks[step] = time }
    }

    /// Milliseconds from the stop to `step`, nil when it never happened.
    public func ms(_ step: Step) -> Int? {
        marks[step].map { Int((($0 - stop) * 1000).rounded()) }
    }

    /// The perf.log line: `dictation finish releaseToCleanMs=… releaseToPasteMs=… …`; steps that
    /// never happened read `-`. `gone` is the fade's start plus its length.
    public var line: String {
        func value(_ ms: Int?) -> String { ms.map(String.init) ?? "-" }
        let gone = ms(.fade).map { $0 + Int((fadeSeconds * 1000).rounded()) }
        var parts = [
            "releaseToHeardMs=\(value(ms(.heard)))",
            "releaseToCleanMs=\(value(ms(.clean)))",
            "releaseToReadMs=\(value(ms(.read)))",
            "releaseToPasteMs=\(value(ms(.paste)))",
            "releaseToFadeMs=\(value(ms(.fade)))",
            "releaseToGoneMs=\(value(gone))",
            "releaseToSeenMs=\(value(ms(.seen)))",
            "releaseToDoneMs=\(value(ms(.done)))",
        ]
        if let readWaitMs { parts.append("readWaitMs=\(readWaitMs)") }
        if let readWasFresh { parts.append("readFresh=\(readWasFresh)") }
        return "dictation finish " + parts.joined(separator: " ")
    }
}
