import Foundation

/// The per-app and per-site Local only switch (Apps & Sites; the user, 2026-12-04, crunch job 122).
/// Stored as `engineOverride == .local`, so it layers like every other choice: an app or site in a
/// category set to Local only is local only, and a site follows its browser's switch. Every model
/// use reads it from here:
/// - suggestions, autocorrect (incl. the strong rewrite and its model choices): `EngineSelection`
///   picks Hunch's own model;
/// - Write for me, dictation cleanup, quick replies: `endpointAllowed` skips their endpoint;
/// - direct prompts: `PromptModel.usable(_:localOnly:)` offers only models on this Mac.
/// Strict for the router-based features: even a server on this Mac (loopback) is skipped there, so
/// the switch means "Hunch's own model"; direct prompts keep the user's earlier rule (2026-12-04,
/// job 61 S2) that a prompt model on this Mac is fine.
public enum LocalOnly {
    /// The switch is on for this app or site (after layering).
    public static func isOn(_ policy: AppPolicy) -> Bool { policy.engineOverride == .local }

    /// A feature may send this app's text to its endpoint (online, or a server on this Mac).
    public static func endpointAllowed(_ policy: AppPolicy) -> Bool { !isOn(policy) }

    /// The value a layer stores for the switch: on, or nil (Default: follow the layers below).
    public static func patchValue(on: Bool) -> EngineKind? { on ? .local : nil }

    /// A layer that turns the switch on (an old `.endpoint` override from a command URL is not "on").
    public static func isOn(layer: AppPolicyPatch?) -> Bool { layer?.engineOverride == .local }
}
