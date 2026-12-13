import Foundation

/// The lean prompt for small models (crunch job 111): on Qwen3 1.7B, a prompt with only the typed text, the place
/// line, the conversation's own tone note and the screen text scored at least as well as the full prompt (inline
/// quality +0.41 [−0.03,+0.88], tone +0.21; drafts unchanged), while dropping the screen text hurt badly. So the lean
/// prompt leaves out the category tone, the place's notes, About me and writing habits, and keeps everything else
/// (screen, clipboard, place line, languages, saved sentences, learned words, a picked style).
public enum LeanPrompt {
    /// Models this size or smaller get the lean prompt by default (Qwen3 1.7B, Gemma 3 1B; the user, 2026-12-11).
    /// Gemma 4 E2B's file says 4.6B, so it keeps the full prompt.
    public static let maxParameterBillions = 1.7

    /// On by default. Off with `defaults write <bundle id> HunchLeanSmallModelPrompt -bool NO` or
    /// `HUNCH_LEAN_SMALL_PROMPT=0` (hunch-eval `replay --full-prompt` sets it). Read once per process.
    public static let smallModelSwitch: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_LEAN_SMALL_PROMPT"] { return env != "0" }
        return UserDefaults.standard.object(forKey: "HunchLeanSmallModelPrompt") as? Bool ?? true
    }()

    /// Eval only: the lean prompt for every model, whatever its size (small-model comparison, 2026-12-11). On with
    /// `HUNCH_LEAN_PROMPT_ALL=1` (hunch-eval `replay --lean-prompt` sets it). Read once per process.
    public static let allModelsSwitch: Bool = ProcessInfo.processInfo.environment["HUNCH_LEAN_PROMPT_ALL"] == "1"

    /// Whether a request to this model gets the lean prompt: small models (size known and at most
    /// `maxParameterBillions`), or every model with the eval switch.
    public static func applies(to profile: ModelProfile, switchOn: Bool = smallModelSwitch,
                               allModels: Bool = allModelsSwitch) -> Bool {
        if allModels { return true }
        guard switchOn, let size = profile.parameterBillions else { return false }
        return size <= maxParameterBillions + 0.001
    }

    /// Trims a prompt input to the lean parts.
    public static func apply(_ input: inout PromptInput) {
        input.appInstructions = input.threadToneNote
        input.aboutWriter = nil
        input.globalInstructions = nil
    }
}
