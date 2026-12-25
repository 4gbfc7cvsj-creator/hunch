import Testing
@testable import HunchCore

/// A new install's settings: tuned defaults, nothing personal, no diagnostics.
struct FirstLaunchDefaultsTests {
    @Test func nothingPersonalAndNoDiagnostics() {
        let s = HunchSettings.firstLaunch
        #expect(s.aboutMe.isEmpty && s.customInstructions.isEmpty)
        #expect(s.modelsFolderPath == nil && s.activeModel == nil && s.writeModel == nil && s.addedModels.isEmpty)
        #expect(s.dictation.speechModel == nil && s.writeShapes == WriteShapeLibrary(custom: [.aiImagePrompts]))
        #expect(s.onboardingCompletedVersion == nil)
        #expect(!s.debugLogging)
    }

    @Test func tunedChoices() {
        let s = HunchSettings.firstLaunch
        #expect(s.autocorrectAction == .fix && s.autocorrectStrength == .balanced && s.autocorrectRewritePause == 0.5)
        // The reread pause can go down to 0.2 s; a new install keeps 0.5 s (the user, 2026-12-21).
        #expect(HunchSettings.rewritePauseRange == 0.2...3 && HunchSettings.rewritePauseRange.contains(s.autocorrectRewritePause))
        #expect(s.midLineByDefault && s.suggestionPauseMs == 50 && s.runtime.contextTokens == 2048)
        #expect(s.learning.enabled && s.learning.styleExamplesEnabled)
        // On, stepping down under GPU load or memory pressure only (the user, 2026-11-29).
        #expect(s.dynamicPower.enabled && s.dynamicPower.useGPU && s.dynamicPower.useMemory)
        #expect(!s.dynamicPower.useBattery && !s.dynamicPower.useHeat && !s.dynamicPower.useLowPowerMode)
        #expect(s.dynamicLength)
        // Plain defaults (files missing a key, tests, evals) stay off.
        #expect(!HunchSettings().dynamicLength && !HunchSettings().dynamicPower.enabled)
        #expect(s.suggestedRepliesEnabled && s.suggestedRepliesLayout == .inlineAtCaret)
        #expect(!s.showWhileWriting && HunchSettings().showWhileWriting)
    }

    @Test func shipsThePawsEffect() {
        let s = HunchSettings.firstLaunch
        #expect(s.appearance.animation == .paws && s.appearance != AppearanceSettings())
        #expect(!s.effectsForQuickReplies)
        #expect(AppearanceSettings.firstLaunchDecode.animation == .decode)
    }
}

@Suite struct ScreenContextLimitDefaultTests {
    @Test func newInstallsCapScreenTextAt500Tokens() {
        #expect(HunchSettings().screenContextTokenLimit == 500)
        #expect(HunchSettings.screenContextTokenRange.contains(HunchSettings.defaultScreenContextTokenLimit))
    }
}
