import Foundation

/// The lean prompt for small models (crunch job 111): on Qwen3 1.7B, a prompt with only the typed text, the place
/// line, the conversation's own tone note and the screen text scored at least as well as the full prompt (inline
/// quality +0.41 [−0.03,+0.88], tone +0.21; drafts unchanged), while dropping the screen text hurt badly. So the lean
/// prompt leaves out the category tone, the place's notes, About me and writing habits, and keeps everything else
/// (screen, clipboard, place line, languages, saved sentences, learned words, a picked style).
public enum LeanPrompt {
    /// Off by default. On with `defaults write <bundle id> HunchLeanQwenPrompt -bool YES` or
    /// `HUNCH_LEAN_QWEN_PROMPT=1`. Read once per process.
    public static let qwenSwitch: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_LEAN_QWEN_PROMPT"] { return env == "1" }
        return UserDefaults.standard.bool(forKey: "HunchLeanQwenPrompt")
    }()

    /// Whether a request to this model family gets the lean prompt.
    public static func applies(to family: ModelFamily, switchOn: Bool = qwenSwitch) -> Bool {
        switchOn && family == .qwen
    }

    /// Trims a prompt input to the lean parts.
    public static func apply(_ input: inout PromptInput) {
        input.appInstructions = input.threadToneNote
        input.aboutWriter = nil
        input.globalInstructions = nil
    }
}
