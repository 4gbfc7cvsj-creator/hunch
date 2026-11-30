import Foundation
import HunchCore
import Security

/// Checks a bundle's code signature against a requirement (normally the running app's designated
/// requirement), so an update is only installed when it is signed by the same certificate as the app that
/// runs. Never install an unsigned or differently signed bundle.
public enum CodeSignatureCheck {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case noRunningRequirement(OSStatus)
        case unreadable(OSStatus)
        case invalid(OSStatus)

        public var description: String {
            switch self {
            case .noRunningRequirement(let s): "Couldn\u{2019}t read Hunch\u{2019}s own signature (\(s))."
            case .unreadable(let s): "The download\u{2019}s signature couldn\u{2019}t be read (\(s))."
            case .invalid(let s): "The download isn\u{2019}t signed like this copy of Hunch (\(s))."
            }
        }
    }

    /// The running process's designated requirement.
    public static func runningRequirement() throws -> SecRequirement {
        var me: SecCode?
        var status = SecCodeCopySelf([], &me)
        guard status == errSecSuccess, let me else { throw Failure.noRunningRequirement(status) }
        var staticMe: SecStaticCode?
        status = SecCodeCopyStaticCode(me, [], &staticMe)
        guard status == errSecSuccess, let staticMe else { throw Failure.noRunningRequirement(status) }
        var req: SecRequirement?
        status = SecCodeCopyDesignatedRequirement(staticMe, [], &req)
        guard status == errSecSuccess, let req else { throw Failure.noRunningRequirement(status) }
        return req
    }

    /// The designated requirement of the bundle at `url`.
    public static func designatedRequirement(ofBundleAt url: URL) throws -> SecRequirement {
        let code = try staticCode(url)
        var req: SecRequirement?
        let status = SecCodeCopyDesignatedRequirement(code, [], &req)
        guard status == errSecSuccess, let req else { throw Failure.unreadable(status) }
        return req
    }

    public static func requirement(_ text: String) -> SecRequirement? {
        var req: SecRequirement?
        return SecRequirementCreateWithString(text as CFString, [], &req) == errSecSuccess ? req : nil
    }

    /// Valid (all architectures, nested code, strict) and satisfying `requirement`.
    public static func validate(bundleAt url: URL, against requirement: SecRequirement) throws {
        let code = try staticCode(url)
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else { throw Failure.invalid(status) }
    }

    /// The requirement as text (`SecRequirementCopyString`).
    public static func text(of requirement: SecRequirement) -> String? {
        var text: CFString?
        return SecRequirementCopyString(requirement, [], &text) == errSecSuccess ? text as String? : nil
    }

    /// Whether a copy with this designated requirement can take an update at all: an ad-hoc signature's
    /// requirement is its own code hash (`cdhash H"…"`), which no other build matches.
    public static func acceptsOtherBuilds(_ requirement: SecRequirement) -> Bool {
        guard let text = text(of: requirement) else { return false }
        return !text.trimmingCharacters(in: .whitespaces).hasPrefix("cdhash")
    }

    private static func staticCode(_ url: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard status == errSecSuccess, let code else { throw Failure.unreadable(status) }
        return code
    }
}

/// The install steps after a DMG is downloaded: mount it, find the app, check its version and signature,
/// put it in place of the running bundle (same path, so macOS keeps Accessibility and Input Monitoring), and
/// unmount. Relaunching is the app's job.
public enum UpdateInstaller {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case mount(String)
        case noApp
        case version(found: String?, offered: String)
        case signature(String)
        case replace(String)

        public var description: String {
            switch self {
            case .mount(let m): "The download couldn\u{2019}t be opened: \(m)"
            case .noApp: "The download has no Hunch app in it."
            case .version(let found, let offered):
                "The download is version \(found ?? "unknown"), not \(offered)."
            case .signature(let m): m
            case .replace(let m): "Hunch couldn\u{2019}t be replaced: \(m)"
            }
        }
    }

    /// Mounts `dmg`, checks the app inside against `requirement` and the versions, and replaces `destination`
    /// with it. `appName` is the bundle to look for ("Hunch.app"); any single `.app` is taken otherwise.
    public static func install(dmg: URL, destination: URL, requirement: SecRequirement,
                               offered: AppVersion, current: AppVersion, appName: String = "Hunch.app") throws {
        let mount = try attach(dmg)
        defer { detach(mount) }
        let found = try findApp(in: mount, named: appName)
        let info = NSDictionary(contentsOf: found.appendingPathComponent("Contents/Info.plist"))
        let version = info?["CFBundleShortVersionString"] as? String
        guard UpdatePolicy.acceptsDownloaded(bundleVersion: version, offered: offered, current: current) else {
            throw Failure.version(found: version, offered: offered.description)
        }
        do { try CodeSignatureCheck.validate(bundleAt: found, against: requirement) } catch {
            throw Failure.signature(String(describing: error))
        }
        try replace(destination, with: found, requirement: requirement)
    }

    /// The hidden staging copy's name prefix next to `destination` (".Hunch.app.update-").
    static func stagingPrefix(for destination: URL) -> String { ".\(destination.lastPathComponent).update-" }

    /// Copies `source` next to `destination` first (same volume), checks the copy's signature is still intact
    /// against `requirement`, then swaps it in. Any failure leaves `destination` as it was and no staging copy.
    static func replace(_ destination: URL, with source: URL, requirement: SecRequirement) throws {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(stagingPrefix(for: destination) + UUID().uuidString.prefix(8))
        do {
            try run("/usr/bin/ditto", [source.path, staging.path])
            try CodeSignatureCheck.validate(bundleAt: staging, against: requirement)
            _ = try fm.replaceItemAt(destination, withItemAt: staging, backupItemName: nil,
                                     options: [.usingNewMetadataOnly])
        } catch {
            try? fm.removeItem(at: staging)
            throw Failure.replace(String(describing: error))
        }
    }

    /// Removes staging copies an interrupted install left next to `destination` (Hunch quit or crashed
    /// between the copy and the swap). Returns how many were removed.
    @discardableResult
    public static func removeLeftovers(nextTo destination: URL) -> Int {
        let folder = destination.deletingLastPathComponent()
        let prefix = stagingPrefix(for: destination)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var removed = 0
        for name in names where name.hasPrefix(prefix) {
            if (try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))) != nil { removed += 1 }
        }
        return removed
    }

    /// The app in the mounted image: `name`, else the only `.app`. A symbolic link is never taken (it could
    /// point out of the image, and the swap would put the link, not the app, in place).
    static func findApp(in folder: URL, named name: String) throws -> URL {
        func isLink(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? true
        }
        let named = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: named.path) {
            guard !isLink(named) else { throw Failure.noApp }
            return named
        }
        let apps = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "app" && !isLink($0) } ?? []
        guard apps.count == 1 else { throw Failure.noApp }
        return apps[0]
    }

    static func attach(_ dmg: URL) throws -> URL {
        let point = FileManager.default.temporaryDirectory
            .appendingPathComponent("hunch-update-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
        do {
            try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen",
                                         "-mountpoint", point.path], timeout: 120)
        } catch {
            try? FileManager.default.removeItem(at: point)
            throw Failure.mount(String(describing: error))
        }
        return point
    }

    static func detach(_ point: URL) {
        _ = try? run("/usr/bin/hdiutil", ["detach", point.path, "-force"], timeout: 60)
        try? FileManager.default.removeItem(at: point)
    }

    struct CommandFailed: Error, CustomStringConvertible {
        let description: String
    }

    /// Runs `tool` with no input (an image's licence prompt can't wait on it) and stops it after `timeout`
    /// seconds, so a stalled `hdiutil` can't hold the install forever.
    @discardableResult
    static func run(_ tool: String, _ args: [String], timeout: TimeInterval = 600) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        let started = Date()
        try p.run()
        let watchdog = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        watchdog.cancel()
        if p.terminationReason == .uncaughtSignal, Date().timeIntervalSince(started) >= timeout {
            throw CommandFailed(description: "\((tool as NSString).lastPathComponent) didn\u{2019}t finish in \(Int(timeout)) s.")
        }
        let text = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            throw CommandFailed(description: "\((tool as NSString).lastPathComponent) failed: "
                + text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return text
    }
}
