// Which features send typing to a model off this Mac (for the "online" markers). Pure.
import Foundation

public enum OnlineUse {
    /// The endpoint is chosen for the feature and is not on this Mac.
    public static func isOnline(source: EngineKind, config: EndpointConfig?) -> Bool {
        guard source == .endpoint, let config else { return false }
        return !EndpointHost.isLoopback(config.baseURL)
    }

    /// Features (not direct prompts, which are sent on purpose) that send text online, by name.
    public static func features(_ settings: HunchSettings) -> [String] {
        var out: [String] = []
        let language = isOnline(source: settings.engine, config: settings.endpoint)
        if language { out.append("suggestions") }
        // Write for me uses the Language Model unless it has its own writing model.
        let writing = settings.useWritingModel
            ? isOnline(source: settings.writeEngine, config: settings.writeEndpoint) : language
        if writing { out.append("Write for me") }
        // Dictation cleanup runs on Write for me's model (speech to text itself stays on this Mac).
        if writing, settings.dictation.enabled, settings.dictation.cleanupEnabled { out.append("dictation cleanup") }
        return out
    }
}
