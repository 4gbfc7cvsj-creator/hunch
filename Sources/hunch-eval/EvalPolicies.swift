// `HUNCH_EVAL_POLICIES=<app-policies.json copy>`: replay requests carry the tone and notes the app sends for each
// case's app or site (Settings → Apps & Sites), and the thread's own tone, as `makeRequest` in the app does.
// Length stays the run's: the length settings are left out here.
import Foundation
import HunchCore
import HunchPolicy

struct EvalPolicies: @unchecked Sendable {
    static let shared: EvalPolicies? = ProcessInfo.processInfo.environment["HUNCH_EVAL_POLICIES"].map { path in
        let patches = JSONPolicyStore(fileURL: URL(fileURLWithPath: path)).userPatches
        return EvalPolicies(resolver: DefaultPolicyResolver(completionsEnabledByDefault: true, userPatches: { patches }))
    }

    let resolver: DefaultPolicyResolver

    /// Cases name the app, not its bundle.
    static let bundles = [
        "Claude": "com.anthropic.claudefordesktop", "ChatGPT": "com.openai.chat", "Messages": "com.apple.MobileSMS",
        "Discord": "com.hnc.Discord", "Slack": "com.tinyspeck.slackmacgap", "Mail": "com.apple.mail",
        "Notes": "com.apple.Notes", "Pages": "com.apple.iWork.Pages", "TextEdit": "com.apple.TextEdit",
        "Outlook": "com.microsoft.Outlook", "LINE": "jp.naver.line.mac", "WhatsApp": "net.whatsapp.WhatsApp",
        "Telegram": "ru.keepcoder.Telegram", "Safari": "com.apple.Safari", "Google Chrome": "com.google.Chrome",
    ]

    func policy(for replayCase: ReplayCase) -> AppPolicy {
        let bundle = Self.bundles[replayCase.app ?? ""] ?? "eval.replay"
        var policy = resolver.resolve(bundleID: bundle, urlHost: replayCase.domain).policy
        policy.length = nil
        policy.dynamicLength = nil
        policy.maxWordsOverride = nil
        return policy
    }
}
