import AVFoundation
import Speech

/// Apple's on-device speech recognizer, for rough words the moment they're said while Whisper waits
/// for a pause (Settings → Dictation → Fill in rough words right away). One request per phrase: each
/// phrase's words come back tagged with its number, and Whisper's text replaces them at the pause.
/// Never leaves the Mac (`requiresOnDeviceRecognition`). Spec: docs/features/dictation-live-words.md
@MainActor
final class RoughRecognizer {
    private let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var tasks: [SFSpeechRecognitionTask] = []
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    /// A phrase's rough words so far: (phrase number, text).
    var onText: ((Int, String) -> Void)?

    static var authorization: SFSpeechRecognizerAuthorizationStatus { SFSpeechRecognizer.authorizationStatus() }

    // The system calls these back on its own queues: built outside the main actor, or Swift's
    // isolation check stops the app (it did on the permission prompt).
    nonisolated static func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization(authorizationHandler(continuation))
        }
    }

    private nonisolated static func authorizationHandler(_ continuation: CheckedContinuation<Bool, Never>)
        -> @Sendable (SFSpeechRecognizerAuthorizationStatus) -> Void {
        { continuation.resume(returning: $0 == .authorized) }
    }

    private nonisolated static func resultHandler(phrase: Int, deliver: @escaping @Sendable (Int, String) -> Void)
        -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, _ in
            guard let text = result?.bestTranscription.formattedString else { return }
            deliver(phrase, text)
        }
    }

    /// Allowed, and able to run on this Mac without a network.
    var available: Bool {
        Self.authorization == .authorized && (recognizer?.isAvailable ?? false)
            && (recognizer?.supportsOnDeviceRecognition ?? false)
    }

    var isRunning: Bool { request != nil }

    /// Starts listening for phrase `phrase`; the previous phrase's request finishes on its own.
    func begin(phrase: Int) {
        request?.endAudio()
        request = nil
        guard available, let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        self.request = request
        let task = recognizer.recognitionTask(with: request, resultHandler: Self.resultHandler(phrase: phrase) { [weak self] phrase, text in
            Task { @MainActor in self?.onText?(phrase, text) }
        })
        tasks.append(task)
        if tasks.count > 4 { tasks.removeFirst().cancel() }
    }

    func append(_ samples: [Float]) {
        guard let request, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        request.append(buffer)
    }

    /// Stops everything; no more words come.
    func stop() {
        onText = nil
        request?.endAudio()
        request = nil
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
    }
}
