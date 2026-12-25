import Foundation
import Testing
@testable import HunchWhisper

/// Each transcription has its own cancel flag (review 8, D1).
@Suite struct CancelFlagsTests {
    @Test func aNewTranscriptionDoesNotReviveACancelledOne() {
        let flags = CancelFlags()
        let old = flags.begin()
        flags.cancelAll()
        let new = flags.begin()
        #expect(old.isCancelled)
        #expect(!new.isCancelled)
    }

    @Test func aLateCancelOfTheOldOneLeavesTheNewOneAlone() {
        let flags = CancelFlags()
        let old = flags.begin()
        let new = flags.begin()
        old.cancel()
        #expect(!new.isCancelled)
    }

    @Test func cancelAllReachesEveryWaitingOneAndNoEndedOne() {
        let flags = CancelFlags()
        let ended = flags.begin(), first = flags.begin(), second = flags.begin()
        flags.end(ended)
        flags.cancelAll()
        #expect(!ended.isCancelled)
        #expect(first.isCancelled && second.isCancelled)
    }

    /// A cancelled transcription stops before it loads the model; one asked for after the cancel gets as
    /// far as loading it.
    @Test func onlyTheCancelledTranscriptionStops() async {
        let whisper = WhisperTranscriber()
        let missing = URL(fileURLWithPath: "/nonexistent/model.bin")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await whisper.transcribe([0], model: missing, prompt: nil)
        }
        await #expect(throws: TranscriptionError.cancelled) { try await cancelled.value }
        await #expect(throws: TranscriptionError.modelMissing(missing.path)) {
            try await whisper.transcribe([0], model: missing, prompt: nil)
        }
    }
}
