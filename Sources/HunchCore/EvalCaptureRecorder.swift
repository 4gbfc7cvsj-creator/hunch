import Foundation

/// Opt-in eval capture (Settings → Privacy → Diagnostics, off by default). For each message typed
/// in an AI chat box, an email or a chat app, saves the screen text the model saw near the start of
/// the message and what was typed, as one replay case per line in ~/Library/Logs/Hunch/eval-captures.jsonl.
/// `hunch-eval capture-cases` turns that file into a local replay set. Plain text on this Mac
/// only; nothing is sent anywhere. A message is saved only when a request carried screen text, so
/// places where screen context is off never get a capture.
@MainActor
public final class EvalCaptureRecorder {
    /// Chats were added 2026-11-28 (the eval's chat cases had no screens; screen-timing results).
    public static let surfaces: Set<SurfaceKind> = [.agentPrompt, .email, .chat]
    /// AI chat apps and sites, webmail and web chats, that the app itself classes as `.unknown`: their
    /// messages are captured under the surface they would have in the replay set.
    static let aiChatApps: Set<String> = ["com.anthropic.claudefordesktop", "com.openai.chat", "com.openai.codex",
                                           "ai.elementlabs.lmstudio"]
    static let aiChatHosts: Set<String> = ["claude.ai", "chatgpt.com", "gemini.google.com"]
    static let mailHosts: Set<String> = ["mail.google.com", "outlook.live.com", "outlook.office.com"]
    static let chatHosts: Set<String> = ["discord.com", "app.slack.com", "web.whatsapp.com", "web.telegram.org",
                                         "messages.google.com", "teams.microsoft.com", "www.messenger.com"]

    /// The surface a message is captured under, or nil when it isn't an AI chat, email or chat field.
    static func captureSurface(_ context: TextContext) -> SurfaceKind? {
        let surface = context.metadata.surface
        if surfaces.contains(surface) { return surface }
        guard surface == .unknown else { return nil }
        if aiChatApps.contains(context.app.bundleID) { return .agentPrompt }
        if let host = context.urlHost {
            if aiChatHosts.contains(host) { return .agentPrompt }
            if mailHosts.contains(host) { return .email }
            if chatHosts.contains(host) { return .chat }
        }
        return nil
    }
    public static let minimumTypedCharacters = 30
    /// Chat messages are short; at 30 most of a chat's messages never got saved (2026-12-06: 2 of
    /// ~45 Discord messages).
    public static let minimumChatCharacters = 15

    public static func minimumCharacters(_ surface: SurfaceKind) -> Int {
        surface == .chat ? minimumChatCharacters : minimumTypedCharacters
    }

    /// Empty for sending: whitespace and the invisible characters some boxes keep after a send
    /// (zero-width space, word joiner, byte-order mark).
    static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0)
            || ["\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}"].contains($0) }
    }

    private struct Message {
        var field: FieldID
        var surface: SurfaceKind
        var app: String?
        var domain: String?
        var windowTitle: String?
        var startBefore: String
        var lastBefore: String
        var screen: String?
        /// The same moment read from a screenshot when `screen` came from Accessibility (dual reads,
        /// `AXChatScreen.dualRead`), for comparing the two.
        var screenOCR: String?
        /// Requests with screen text that came from another field while this message was open.
        var otherFieldRequests = 0
    }

    private let isEnabled: () -> Bool
    private let fileURL: URL
    private let skipLogURL: URL?
    private var message: Message?

    /// Where captures are saved: ~/Library/Logs/Hunch/eval-captures.jsonl.
    public static var defaultFileURL: URL { DrawDebugLog.logDirectory.appendingPathComponent("eval-captures.jsonl") }
    /// Why a typed message wasn't saved, one line each (reason, app, surface, length; never the text):
    /// ~/Library/Logs/Hunch/eval-capture-skips.log.
    public static var defaultSkipLogURL: URL { DrawDebugLog.logDirectory.appendingPathComponent("eval-capture-skips.log") }

    /// How many captures the file holds (nil when there is no file).
    public static func savedCount(at url: URL = defaultFileURL) -> Int? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    /// Deletes every saved capture.
    public static func deleteSaved(at url: URL = defaultFileURL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    public init(isEnabled: @escaping () -> Bool, fileURL: URL = EvalCaptureRecorder.defaultFileURL,
                skipLogURL: URL? = EvalCaptureRecorder.defaultSkipLogURL) {
        self.isEnabled = isEnabled
        self.fileURL = fileURL
        self.skipLogURL = skipLogURL
    }

    /// A gated context for the focused field (focus or a text change).
    public func noteContext(_ context: TextContext) {
        guard isEnabled() else { message = nil; return }
        if var current = message, current.field == context.field {
            let before = context.before
            // The box emptied or was replaced (message sent, draft cleared): the message is done.
            let sent = Self.isBlank(before)
                || (!before.hasPrefix(current.startBefore) && before.count < current.lastBefore.count / 2)
            if sent {
                finish()
                start(context)
            } else {
                current.lastBefore = before
                message = current
            }
            return
        }
        finish()
        start(context)
    }

    /// The screen text a request sent to the model; the first one in a message is kept.
    public func noteRequest(_ context: TextContext, screen: String?, screenOCR: String? = nil) {
        guard var current = message, let screen, !screen.isEmpty else { return }
        guard current.field == context.field else {
            current.otherFieldRequests += 1
            message = current
            return
        }
        guard current.screen == nil else { return }
        current.screen = screen
        current.screenOCR = screenOCR
        message = current
    }

    public func focusEnded() {
        finish()
    }

    private func start(_ context: TextContext) {
        guard let surface = Self.captureSurface(context) else { message = nil; return }
        message = Message(field: context.field, surface: surface, app: context.app.localizedName,
                          domain: context.urlHost, windowTitle: context.windowTitle,
                          startBefore: context.before, lastBefore: context.before, screen: nil)
    }

    private func finish() {
        defer { message = nil }
        guard isEnabled(), let m = message else { return }
        guard m.lastBefore.hasPrefix(m.startBefore) else {
            return skipped("startChanged", m, typed: m.lastBefore.count)
        }
        let typed = String(m.lastBefore.dropFirst(m.startBefore.count))
        let length = typed.trimmingCharacters(in: .whitespacesAndNewlines).count
        guard length > 0 else { return }   // nothing typed: not a message
        guard let screen = m.screen else {
            return skipped(m.otherFieldRequests > 0 ? "screenOnOtherField" : "noScreen", m, typed: length)
        }
        guard length >= Self.minimumCharacters(m.surface) else { return skipped("tooShort", m, typed: length) }
        // A message with anything secret-looking (an API key, a password line) isn't saved at all:
        // learned history skips such sentences too, and the screen text was filtered already.
        guard ![typed, m.startBefore, m.windowTitle ?? ""].contains(where: { SecretSanitizer.containsSecret($0) })
        else { return skipped("secret", m, typed: length) }
        // Seconds alone repeat when two messages finish in the same second (sent, then focus lost).
        let id = "cap-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6).lowercased())"
        let record = Record(id: id, surface: m.surface, tags: ["capture"],
                            app: m.app, domain: m.domain, windowTitle: m.windowTitle, screen: screen,
                            screenOCR: m.screenOCR,
                            prefix: m.startBefore.isEmpty ? nil : m.startBefore, text: typed,
                            capturedAt: ISO8601DateFormatter().string(from: Date()))
        guard var line = try? JSONEncoder().encode(record) else { return }
        line.append(0x0A)
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    /// One line in the skip log: no text, only why, where and how long.
    private func skipped(_ reason: String, _ m: Message, typed: Int) {
        guard let url = skipLogURL else { return }
        let line = "\(ISO8601DateFormatter().string(from: Date())) skip reason=\(reason) app=\(m.app ?? "?") "
            + "surface=\(m.surface.rawValue) typed=\(typed) otherFieldRequests=\(m.otherFieldRequests)\n"
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    /// Same keys as a replay case (`hunch-eval`'s `ReplayCase`), plus when it was captured.
    private struct Record: Encodable {
        var id: String
        var surface: SurfaceKind
        var tags: [String]
        var app: String?
        var domain: String?
        var windowTitle: String?
        var screen: String
        var screenOCR: String?
        var prefix: String?
        var text: String
        var capturedAt: String
    }
}
