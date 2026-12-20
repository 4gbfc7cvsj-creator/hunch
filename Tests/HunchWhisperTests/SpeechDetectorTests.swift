import AVFoundation
import Foundation
import Testing
@testable import HunchWhisper

/// Silero VAD on synthesized speech: loud, very quiet, and silence. Needs the bundled model
/// (`Resources/VAD`) and `/usr/bin/say`.
@Suite struct SpeechDetectorTests {
    static let model = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Resources/VAD/ggml-silero-v5.1.2.bin").standardizedFileURL

    /// "Let me think about that for a second" as 16 kHz mono floats.
    private func speech() throws -> [Float] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vad-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", url.path, "--data-format=LEF32@16000", "Let me think about that for a second."]
        try say.run()
        say.waitUntilExit()
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    /// Feeds `samples` in mic-sized pieces; returns each piece's probability.
    private func feed(_ detector: SpeechDetector, _ samples: [Float]) -> [Float] {
        stride(from: 0, to: samples.count, by: 1600).compactMap {
            detector.probabilitySync(of: Array(samples[$0..<min(samples.count, $0 + 1600)]))
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: model.path)))
    func hearsSpeechLoudAndSoftButNotSilence() throws {
        let detector = try #require(SpeechDetector(model: Self.model))
        let voice = try speech()
        let loud = feed(detector, voice)
        detector.reset()
        // About 26 dB quieter: a soft voice at arm's length from a laptop mic.
        let soft = feed(detector, voice.map { $0 * 0.05 })
        detector.reset()
        var rng = SystemRandomNumberGenerator()
        let room = feed(detector, (0..<32_000).map { _ in Float.random(in: -0.002...0.002, using: &rng) })
        print("loud max \(loud.max()!) soft max \(soft.max()!) room max \(room.max()!)")
        #expect(loud.max()! > 0.8)
        #expect(soft.max()! > 0.5)
        #expect(room.max()! < 0.3)
    }
}
