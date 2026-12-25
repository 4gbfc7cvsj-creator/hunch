import Foundation

/// The prompt for larger Gemma 4 models (2026-12-23, docs/features/gemma-12b-results-20261223.md): 12B with a more
/// detailed instruction and up to 3,500 tokens of screen text did better than E4B on moments it hadn't seen (+1.3
/// words taken per suggestion). The same recipe did nothing for E4B (+0.1), so it stays off there; 26B did worse
/// than 12B and wasn't tested with it.
public enum LargeModelPrompt {
    /// Gemma 4 12B only.
    public static let parameterBillions: ClosedRange<Double> = 10...16
    /// Screen text for these models while the setting is at its default; a value the user picked is kept.
    public static let screenTokenLimit = 3500
    /// Context to load them with, so the longer screen text fits next to everything else.
    public static let contextTokens = 8192

    /// On by default. Off with `defaults write <bundle id> HunchLargeModelPrompt -bool NO` or
    /// `HUNCH_LARGE_MODEL_PROMPT=0` (evals that compare wordings on 12B). Read once per process.
    public static let isOn: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_LARGE_MODEL_PROMPT"] { return env != "0" }
        return UserDefaults.standard.object(forKey: "HunchLargeModelPrompt") as? Bool ?? true
    }()

    public static func applies(family: ModelFamily, isInstruct: Bool, parameterBillions size: Double?,
                               switchOn: Bool = isOn) -> Bool {
        guard switchOn, family == .gemma, isInstruct, let size else { return false }
        return parameterBillions.contains(size)
    }

    public static func applies(to profile: ModelProfile, switchOn: Bool = isOn) -> Bool {
        // Gemma 3 has a 12B too: only Gemma 4's template closes an empty thought block.
        applies(family: profile.family, isInstruct: profile.isInstruct, parameterBillions: profile.parameterBillions,
                switchOn: switchOn) && profile.markers?.reasoningOff != nil
    }

    public static func apply(_ input: inout PromptInput) {
        if input.screenTokenLimit == HunchSettings.defaultScreenContextTokenLimit { input.screenTokenLimit = screenTokenLimit }
    }
}
