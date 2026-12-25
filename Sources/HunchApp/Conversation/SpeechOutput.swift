@preconcurrency import AVFoundation
import Foundation
import HunchCore

/// Reads text aloud (EXPERIMENTAL voice conversation mode). With no voice picked it uses the System
/// Voice from System Settings → Accessibility → Spoken Content, which can be a Siri voice:
/// `say` with no voice speaks in it (the same audio as the deprecated `NSSpeechSynthesizer`'s default,
/// and unlike any voice `AVSpeechSynthesizer` lists), though apps can't pick a Siri voice by name. A
/// picked voice goes through `AVSpeechSynthesizer`; Premium and Enhanced ones are free downloads in
/// Spoken Content.
@MainActor
final class SpeechOutput: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    /// `say` speaking in the System Voice; the text goes in on stdin, never on its command line.
    private var system: Process?
    /// Which speech a finish belongs to (a stopped `say` reports its end after the next one started).
    private var generation = 0
    private var waiting: CheckedContinuation<Bool, Never>?
    /// The utterance being spoken: a cut one reports its end after the next one started.
    private var current: AVSpeechUtterance?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    var isSpeaking: Bool { synthesizer.isSpeaking || system?.isRunning == true }

    /// `AVSpeechUtterance.rate` (0.5 = normal) as words per minute for the System Voice.
    static func wordsPerMinute(_ rate: Double) -> Float { Float(ReadingTime.wordsPerMinute(rate)) }

    /// Speaks `text` and returns when it is done: true when it finished, false when `stop()` cut it.
    /// `voiceIdentifier` nil speaks in the System Voice.
    func speak(_ text: String, voiceIdentifier: String?, rate: Double) async -> Bool {
        stop()
        guard let voiceIdentifier, AVSpeechSynthesisVoice(identifier: voiceIdentifier) != nil else {
            return await speakInSystemVoice(text, rate: rate)
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice(voiceIdentifier)
        utterance.rate = Float(rate)
        utterance.postUtteranceDelay = 0.1
        return await withCheckedContinuation { continuation in
            waiting = continuation
            current = utterance
            synthesizer.speak(utterance)
        }
    }

    private func speakInSystemVoice(_ text: String, rate: Double) async -> Bool {
        generation += 1
        let mine = generation
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-r", String(Int(Self.wordsPerMinute(rate)))]
        let input = Pipe()
        say.standardInput = input
        say.standardOutput = FileHandle.nullDevice
        say.standardError = FileHandle.nullDevice
        say.terminationHandler = { [weak self] process in
            let done = process.terminationReason == .exit && process.terminationStatus == 0
            Task { @MainActor in
                guard let self, self.generation == mine else { return }
                self.system = nil
                self.finish(done)
            }
        }
        return await withCheckedContinuation { continuation in
            waiting = continuation
            do {
                try say.run()
                system = say
                input.fileHandleForWriting.write(Data(text.utf8))
                try? input.fileHandleForWriting.close()
            } catch {
                finish(false)
            }
        }
    }

    func stop() {
        current = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        if let system, system.isRunning { system.terminate() }
        system = nil
        generation += 1
        finish(false)
    }

    private func finish(_ completed: Bool) {
        guard let wait = waiting else { return }
        waiting = nil
        wait.resume(returning: completed)
    }

    private func finish(_ ended: ObjectIdentifier, _ completed: Bool) {
        guard let current, ObjectIdentifier(current) == ended else { return }
        self.current = nil
        finish(completed)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let ended = ObjectIdentifier(utterance)
        Task { @MainActor in self.finish(ended, true) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let ended = ObjectIdentifier(utterance)
        Task { @MainActor in self.finish(ended, false) }
    }

    // MARK: Voices

    struct Voice: Identifiable, Hashable {
        let id: String
        let name: String
        let language: String
        /// 3 Premium, 2 Enhanced, 1 the basic voice.
        let quality: Int

        var label: String {
            let kind = quality >= 3 ? " (Premium)" : quality == 2 ? " (Enhanced)" : ""
            let place = Locale.current.localizedString(forIdentifier: language) ?? language
            return "\(name)\(kind), \(place)"
        }
    }

    /// The installed voices for the user's languages, best first. Novelty voices are left out.
    static func voices() -> [Voice] {
        let preferred = Set(Locale.preferredLanguages.map { String($0.prefix(2)) })
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { preferred.contains(String($0.language.prefix(2))) }
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
            .map { Voice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue) }
            .sorted { ($0.quality, $1.name) > ($1.quality, $0.name) }
    }

    /// The chosen voice if it is still installed, else the best one for the user's first language.
    static func voice(_ identifier: String?) -> AVSpeechSynthesisVoice? {
        if let identifier, let chosen = AVSpeechSynthesisVoice(identifier: identifier) { return chosen }
        let language = Locale.preferredLanguages.first ?? "en-US"
        let all = AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
        let exact = all.filter { $0.language == language }
        let same = all.filter { $0.language.prefix(2) == language.prefix(2) }
        return (exact.isEmpty ? same : exact).max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: language)
    }

    /// Whether any Premium or Enhanced voice is installed for the user's languages.
    static var hasGoodVoice: Bool { voices().contains { $0.quality >= 2 } }
}
