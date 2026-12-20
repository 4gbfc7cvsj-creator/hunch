// Voice activity detection for voice conversation turns: Silero VAD (whisper.cpp's copy) on the live mic.
// Spec: docs/features/voice-conversation.md
import Foundation
internal import whisper

/// Tells speech from silence by its sound, not its loudness, so soft talking and trailing-off words
/// still count. Feed it the mic's 16 kHz samples as they come; it keeps its state between calls
/// (one turn at a time: `reset()` between turns). Runs on its own serial queue. Never logs audio.
public final class SpeechDetector: @unchecked Sendable {
    /// Silero looks at 512 samples (32 ms at 16 kHz) at a time.
    public static let window = 512

    private let queue = DispatchQueue(label: "hunch.vad", qos: .userInitiated)
    // Touched only on `queue`.
    private var context: OpaquePointer?
    private var pending: [Float] = []

    /// nil when the model can't be loaded.
    public init?(model: URL) {
        whisper_log_set({ _, _, _ in }, nil)
        var params = whisper_vad_default_context_params()
        params.n_threads = 1
        params.use_gpu = false
        guard let ctx = whisper_vad_init_from_file_with_params(model.path, params) else { return nil }
        context = ctx
    }

    deinit {
        if let context { whisper_vad_free(context) }
    }

    /// Starts a new turn: forgets the audio and the model's memory of it.
    public func reset() {
        queue.async { [self] in
            pending.removeAll()
            if let context { whisper_vad_reset_state(context) }
        }
    }

    /// The highest speech probability (0...1) in `samples` plus whatever was left over from the last
    /// call; nil when there wasn't a whole window yet.
    public func probability(of samples: [Float]) async -> Float? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: run(samples)) }
        }
    }

    /// Same, blocking (tests and probes).
    public func probabilitySync(of samples: [Float]) -> Float? {
        queue.sync { run(samples) }
    }

    private func run(_ samples: [Float]) -> Float? {
        guard let context else { return nil }
        pending.append(contentsOf: samples)
        let whole = pending.count / Self.window * Self.window
        guard whole > 0 else { return nil }
        let ok = pending.withUnsafeBufferPointer { buffer in
            whisper_vad_detect_speech_no_reset(context, buffer.baseAddress, Int32(whole))
        }
        pending.removeFirst(whole)
        guard ok else { return nil }
        let count = Int(whisper_vad_n_probs(context))
        guard count > 0, let probs = whisper_vad_probs(context) else { return nil }
        var best: Float = 0
        for i in 0..<count { best = max(best, probs[i]) }
        return best
    }
}
