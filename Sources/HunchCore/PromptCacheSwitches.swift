import Foundation

/// Prompt-cache switches (crunch jobs 25–26), read once per process.
public enum PromptCacheSwitches {
    /// The writer (suggested replies, dictation clean-up and write-for-me on the suggestion model)
    /// keeps its prompt in a parked slot of its own, so it no longer evicts the suggestion prompt.
    /// On by default (in the user's own use since 2026-11-29); off with `defaults write <bundle id>
    /// HunchWriterOwnCache -bool NO` or the environment variable `HUNCH_WRITER_OWN_CACHE=0`. Read at
    /// model load (the context gets one more sequence; the cache is shared, so no more memory).
    public static let writerOwnCache: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_WRITER_OWN_CACHE"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "HunchWriterOwnCache") as? Bool ?? true
    }()

    /// Recent fields keep their prompts in the cache, so switching back to one reuses its prompt
    /// instead of rebuilding it. On by default (2026-12-11), with a budget by the Mac's memory tier
    /// (`fieldCacheBudget(standardOrLarger:large:)`; none under 16 GB); off with `defaults write
    /// <bundle id> HunchFieldPromptCache -bool NO` or `HUNCH_FIELD_PROMPT_CACHE=0`. Read at model load.
    public static let fieldCache: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_FIELD_PROMPT_CACHE"] { return env != "0" }
        return UserDefaults.standard.object(forKey: "HunchFieldPromptCache") as? Bool ?? true
    }()

    /// Screen text cut at whole lines, its start kept per field while the text from there fits
    /// (crunch job 26), so new lines at the end of the screen don't rebuild the prompt from the screen's
    /// first line. On by default (the user, 2026-11-29); off with `defaults write <bundle id>
    /// HunchScreenLineWindow -bool NO` or `HUNCH_SCREEN_LINE_WINDOW=0`.
    public static let screenLineWindow: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_SCREEN_LINE_WINDOW"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "HunchScreenLineWindow") as? Bool ?? true
    }()

    /// Sticky screen lines (crunch job 26): an OCR re-read of a near-identical line keeps the field's
    /// previous text for it (`ScreenStickyLines`). On by default (the user, 2026-11-29); off with
    /// `defaults write <bundle id> HunchScreenStickyLines -bool NO` or `HUNCH_SCREEN_STICKY_LINES=0`.
    public static let screenStickyLines: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_SCREEN_STICKY_LINES"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "HunchScreenStickyLines") as? Bool ?? true
    }()

    /// Sticky lines leave a line alone when its digits changed (code review job 35, P1-3): an edited time,
    /// date, count or price above the newest two lines isn't hidden behind the old read. On by default (the
    /// user, 2026-11-30); off with `defaults write <bundle id> HunchStickyKeepsDigitEdits -bool NO` or
    /// `HUNCH_STICKY_KEEPS_DIGIT_EDITS=0`.
    public static let stickyKeepsDigitEdits: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_STICKY_KEEPS_DIGIT_EDITS"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "HunchStickyKeepsDigitEdits") as? Bool ?? true
    }()

    /// Speaker runs (crunch job 27): the screen block says a chat side's label once per run of that
    /// speaker's lines ("Them:" again only after a "Me:" turn), not on every message group. A block that
    /// starts mid-run still opens with its speaker's label. On by default (the user, 2026-11-29); off with
    /// `defaults write <bundle id> HunchSpeakerRuns -bool NO` or `HUNCH_SPEAKER_RUNS=0`.
    public static let speakerRuns: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_SPEAKER_RUNS"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "HunchSpeakerRuns") as? Bool ?? true
    }()

    /// Learned footers (crunch job 28): interface lines an app keeps showing next to the field across
    /// chats are learned per app and dropped from the screen text; listed in Settings > Learned data.
    /// On by default (the user, 2026-11-29); off with `defaults write <bundle id> HunchLearnedFooters
    /// -bool NO` or `HUNCH_LEARNED_FOOTERS=0`.
    public static let learnedFooters: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_LEARNED_FOOTERS"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "HunchLearnedFooters") as? Bool ?? true
    }()

    /// Learned footers' candidate counts saved across launches (crunch job 67), as hashes only, so a
    /// relaunch doesn't start them over (Claude desktop counts days, so it never reached 3 between
    /// relaunches). On by default (the user, 2026-12-02); off with `defaults write <bundle id>
    /// HunchLearnedFooterCounts -bool NO` or `HUNCH_LEARNED_FOOTER_COUNTS=0`.
    public static let footerCounts: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_LEARNED_FOOTER_COUNTS"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "HunchLearnedFooterCounts") as? Bool ?? true
    }()

    /// Cache memory the kept field prompts may reserve on a 24 GB or larger Mac (E4B: 3 prompts,
    /// E2B 8, Qwen3 1.7B 1).
    public static let fieldCacheLargeBytes = 200 << 20
    /// The same on a 16–23 GB Mac (E2B: 3 prompts, E4B 1, Qwen3 1.7B none).
    public static let fieldCacheStandardBytes = 64 << 20
    /// Prompt length a kept slot is sized for (live prompts: p50 ~800, p90 ~1,600 tokens).
    public static let fieldCacheTokensPerPrompt = 1_100
    /// Most kept slots, whatever the budget allows.
    public static let fieldCacheMaxSlots = 8

    /// The budget for a Mac's memory tier: none under 16 GB, `fieldCacheStandardBytes` for 16–23 GB,
    /// `fieldCacheLargeBytes` for 24 GB or more (the tiers of `ModelRecommender.tier(ramBytes:)`).
    public static func fieldCacheBudget(standardOrLarger: Bool, large: Bool) -> Int {
        guard standardOrLarger else { return 0 }
        return large ? fieldCacheLargeBytes : fieldCacheStandardBytes
    }

    /// Kept slots and extra context cells for a model whose cache takes `bytesPerToken` per token,
    /// within `budgetBytes`.
    public static func fieldCacheSizing(bytesPerToken: Int, budgetBytes: Int) -> (slots: Int, extraTokens: Int) {
        guard bytesPerToken > 0, budgetBytes > 0 else { return (0, 0) }
        let tokens = budgetBytes / bytesPerToken
        let slots = min(fieldCacheMaxSlots, tokens / fieldCacheTokensPerPrompt)
        guard slots > 0 else { return (0, 0) }
        return (slots, min(tokens, slots * fieldCacheTokensPerPrompt * 3 / 2))
    }

    /// Parked-prompt slots a context gets: the rewrite pass's, plus the writer's when switched on.
    public static var parkSlots: Int { writerOwnCache ? 2 : 1 }
}

/// What `selectKeptPrompt(for:key:)` did before a sync (perf/prompt logs).
public enum KeptPromptChange: Sendable, Equatable {
    case none
    /// This field's kept prompt came back, sharing `gain` more tokens than sequence 0 did.
    case swapped(gain: Int)
    /// The outgoing field's prompt was kept before the sync overwrote it.
    case saved
}
