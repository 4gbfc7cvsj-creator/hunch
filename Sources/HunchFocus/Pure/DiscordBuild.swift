import Foundation

/// Which Discord desktop build is running. Discord is moving from its Electron app to a new one on
/// the Chromium Embedded Framework (rolled out to some users from 2026-12, not all yet), and the two
/// answer accessibility differently: the new one's empty message box reports no caret position
/// (every range comes back zero-sized) and no text colors. Both must keep working until the old one
/// is gone.
public enum DiscordBuild: Equatable, Sendable {
    /// The Electron app (`Electron Framework.framework`).
    case electron
    /// The new app (`Chromium Embedded Framework.framework`).
    case chromiumEmbedded
    /// Neither framework found (not Discord, or a layout not seen yet).
    case unknown

    public static let bundleID = "com.hnc.Discord"

    /// The build from the names in the running app bundle's `Contents/Frameworks`.
    public static func classify(frameworks: [String]) -> DiscordBuild {
        if frameworks.contains("Electron Framework.framework") { return .electron }
        if frameworks.contains("Chromium Embedded Framework.framework") { return .chromiumEmbedded }
        return .unknown
    }

    /// The build of a running app bundle (the one the process runs from: Discord's launcher in
    /// /Applications starts the real app from its own support folder).
    public static func detect(bundleURL: URL?) -> DiscordBuild {
        guard let url = bundleURL?.appendingPathComponent("Contents/Frameworks"),
              let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return .unknown }
        return classify(frameworks: names)
    }
}
