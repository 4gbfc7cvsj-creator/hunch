import AppKit
import HunchCore
import HunchModels
import Observation
import SwiftUI

/// Check for Updates and the automatic check. One request to GitHub's "latest release" endpoint per check;
/// nothing about the user is sent. Installing always waits for the user's click: the DMG is downloaded,
/// its app must be signed like the running one (`CodeSignatureCheck`), then it replaces this bundle in place
/// (same path, so the Accessibility and Input Monitoring grants stay) and Hunch relaunches.
///
/// Debug override: `defaults write local.hunch.app HunchUpdateFeedURL file:///path/latest.json` points the
/// check at a local copy of GitHub's response (its DMG link can be a file URL too), so nothing is published
/// to test it.
@MainActor @Observable
final class UpdateController {
    static let shared = UpdateController()

    enum State: Equatable {
        case idle
        case checking
        case upToDate(String)
        case available(ReleaseInfo)
        case downloading(ReleaseInfo, Double?)
        case installing(ReleaseInfo)
        case failed(String)
    }

    private(set) var state: State = .idle
    /// A newer version found by an automatic check, shown in the menu until installed or skipped.
    private(set) var pending: ReleaseInfo?
    /// Called when `pending` changes (the menu bar menu updates its item).
    @ObservationIgnored var onPendingChange: () -> Void = {}

    static let automaticKey = "HunchAutomaticUpdateChecks"
    static let lastCheckKey = "HunchLastUpdateCheck"
    static let feedOverrideKey = "HunchUpdateFeedURL"
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/4gbfc7cvsj-creator/hunch/releases/latest")!

    /// Off unless the user turns it on (a default change is the user's call).
    var automaticChecks: Bool {
        get { access(keyPath: \.automaticChecks); return UserDefaults.standard.bool(forKey: Self.automaticKey) }
        set {
            withMutation(keyPath: \.automaticChecks) { UserDefaults.standard.set(newValue, forKey: Self.automaticKey) }
            if newValue { checkAutomaticallyIfDue() }
        }
    }

    var currentVersion: AppVersion {
        AppVersion(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") ?? AppVersion("0")!
    }

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var window: NSWindow?

    /// At launch: an automatic check if one is due, then a look every hour (a check runs once a day).
    func start() {
        // A staging copy left by an install that was cut off (Hunch quit between the copy and the swap).
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" {
            Task.detached(priority: .utility) { UpdateInstaller.removeLeftovers(nextTo: bundle) }
        }
        checkAutomaticallyIfDue()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in UpdateController.shared.checkAutomaticallyIfDue() }
        }
    }

    func checkAutomaticallyIfDue() {
        guard automaticChecks, !busy else { return }
        let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date
        guard UpdatePolicy.isDue(lastCheck: last, now: Date()) else { return }
        Task { await check(userInitiated: false) }
    }

    /// "Check for Updates…": opens the window and checks.
    func checkFromMenu() {
        showWindow()
        if !busy { Task { await check(userInitiated: true) } }
    }

    private var installBusy: Bool {
        switch state {
        case .downloading, .installing: true
        default: false
        }
    }

    private var busy: Bool {
        switch state {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    func check(userInitiated: Bool) async {
        if userInitiated { state = .checking }
        do {
            var request = URLRequest(url: feedURL, timeoutInterval: 20)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Hunch", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                switch http.statusCode {
                case 404: throw Message("No release found.")
                case 403, 429: throw Message("GitHub is limiting requests right now. Try again in an hour.")
                default: throw Message("GitHub answered \(http.statusCode).")
                }
            }
            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
            let release = try ReleaseInfo.parse(gitHubJSON: data)
            switch UpdatePolicy.compare(current: currentVersion, latest: release) {
            case .upToDate(let v):
                setPending(nil)
                if userInitiated, !installBusy { state = .upToDate(v.description) }
            case .available(let r):
                setPending(r)
                // Never over a download or install in progress (its Install button would come back).
                if (userInitiated || window?.isVisible == true), !installBusy { state = .available(r) }
            }
        } catch {
            if userInitiated, !installBusy { state = .failed(Self.describe(error)) }
        }
    }

    func install(_ release: ReleaseInfo) {
        guard !installBusy else { return }
        let destination = Bundle.main.bundleURL
        guard destination.pathExtension == "app" else {
            state = .failed("Updates install only into the Hunch app, not a development build.")
            return
        }
        // Run from the download folder without moving it: macOS runs it from a hidden read-only copy.
        if destination.path.contains("/AppTranslocation/") {
            state = .failed("Move Hunch to your Applications folder first, open it from there, then install the update.")
            return
        }
        // A copy signed ad hoc matches only itself, so no download could pass the check: say so before downloading.
        if let own = try? CodeSignatureCheck.runningRequirement(), !CodeSignatureCheck.acceptsOtherBuilds(own) {
            state = .failed("This copy of Hunch isn\u{2019}t signed in a way that lets it update itself. Install the update from its download page.")
            return
        }
        guard FileManager.default.isWritableFile(atPath: destination.deletingLastPathComponent().path) else {
            state = .failed("Hunch can\u{2019}t write to \(destination.deletingLastPathComponent().path). Install the update from its download page.")
            return
        }
        state = .downloading(release, nil)
        let current = currentVersion
        Task {
            var dmg: URL?
            defer { if let dmg { try? FileManager.default.removeItem(at: dmg) } }
            do {
                let file = try await download(release)
                dmg = file
                state = .installing(release)
                try await Task.detached(priority: .userInitiated) {
                    let requirement = try CodeSignatureCheck.runningRequirement()
                    try UpdateInstaller.install(dmg: file, destination: destination, requirement: requirement,
                                                offered: release.version, current: current)
                }.value
                if let dmg { try? FileManager.default.removeItem(at: dmg) }
                dmg = nil
                relaunch(destination)
            } catch {
                state = .failed(Self.describe(error))
            }
        }
    }

    func skip() {
        setPending(nil)
        window?.close()
    }

    func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
                             styleMask: [.titled, .closable], backing: .buffered, defer: true)
            w.title = "Software Update"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: UpdateView(controller: self))
            w.center()
            window = w
        }
        if let pending, !busy { state = .available(pending) }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Private

    private struct Message: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    private var feedURL: URL {
        UserDefaults.standard.string(forKey: Self.feedOverrideKey).flatMap(URL.init(string:)) ?? Self.latestReleaseURL
    }

    private func setPending(_ release: ReleaseInfo?) {
        guard pending != release else { return }
        pending = release
        onPendingChange()
    }

    private func download(_ release: ReleaseInfo) async throws -> URL {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("Hunch-\(release.version).dmg")
        try? FileManager.default.removeItem(at: target)
        if release.dmgURL.isFileURL {
            try FileManager.default.copyItem(at: release.dmgURL, to: target)
            return target
        }
        let (file, response) = try await URLSession.shared.download(from: release.dmgURL)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            try? FileManager.default.removeItem(at: file)
            throw Message("The download failed (\(http.statusCode)).")
        }
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }

    /// Opens the new copy once this one has quit (a second copy can't start while this one runs).
    private func relaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \(getpid()) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"", app.path]
        do {
            try p.run()
        } catch {
            // Without the helper the new copy wouldn't open: stay running and say so.
            state = .failed("Hunch is updated. Quit and open it again to use the new version.")
            return
        }
        NSApp.terminate(nil)
    }

    private static func describe(_ error: Error) -> String {
        if let e = error as? ReleaseInfo.ParseError {
            switch e {
            case .noDMG: return "The newest release has no download for Mac."
            default: return "GitHub\u{2019}s answer couldn\u{2019}t be read."
            }
        }
        if (error as NSError).domain == NSURLErrorDomain { return "Couldn\u{2019}t reach GitHub. Check the connection." }
        return String(describing: error)
    }
}

/// The Software Update window.
struct UpdateView: View {
    let controller: UpdateController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(.headline)
                    Text("This copy: \(controller.currentVersion.description)").font(.caption).foregroundStyle(.secondary)
                }
            }
            content
        }
        .padding(20)
        .frame(width: 460, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var headline: String {
        switch controller.state {
        case .idle, .checking: "Checking for updates\u{2026}"
        case .upToDate: "Hunch is up to date"
        case .available(let r), .downloading(let r, _), .installing(let r): "\(r.title) is available"
        case .failed: "Update didn\u{2019}t work"
        }
    }

    @ViewBuilder private var content: some View {
        switch controller.state {
        case .idle, .checking:
            ProgressView().controlSize(.small)
        case .upToDate:
            HStack { Spacer(); Button("OK") { NSApp.keyWindow?.close() }.keyboardShortcut(.defaultAction) }
        case .available(let r):
            notes(r)
            HStack {
                if let page = r.pageURL { Link("View on GitHub", destination: page).font(.callout) }
                Spacer()
                Button("Not Now") { controller.skip() }
                Button("Install and Relaunch") { controller.install(r) }.keyboardShortcut(.defaultAction)
            }
        case .downloading(let r, _):
            notes(r)
            ProgressView("Downloading\u{2026}").progressViewStyle(.linear)
        case .installing(let r):
            notes(r)
            ProgressView("Checking the signature and installing\u{2026}").progressViewStyle(.linear)
        case .failed(let message):
            Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Try Again") { Task { await controller.check(userInitiated: true) } }
            }
        }
    }

    private func notes(_ r: ReleaseInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What\u{2019}s new").font(.subheadline.weight(.semibold))
            ScrollView {
                Text((try? AttributedString(markdown: r.whatsNew,
                                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                     ?? AttributedString(r.whatsNew))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 160)
        }
    }
}
