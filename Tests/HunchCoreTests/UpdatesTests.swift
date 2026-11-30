import Foundation
import Testing
@testable import HunchCore

@Suite struct UpdatesTests {
    private func v(_ s: String) -> AppVersion { AppVersion(s)! }

    @Test func versionsCompareByNumberNotText() {
        #expect(v("1.0.10") > v("1.0.9"))
        #expect(v("v1.0.3") > v("1.0.2"))
        #expect(v("1.1") == v("1.1.0"))
        #expect(v("2") > v("1.99.99"))
        #expect(!(v("1.0.2") > v("1.0.2")))
    }

    @Test func badVersionsAreRefused() {
        #expect(AppVersion("") == nil)
        #expect(AppVersion("1.0.3-beta") == nil)
        #expect(AppVersion("1..2") == nil)
        #expect(AppVersion("latest") == nil)
    }

    private func json(tag: String = "v1.0.3", draft: Bool = false, pre: Bool = false,
                      assets: [String] = ["Hunch-1.0.3.dmg"], body: String = "") -> Data {
        let a = assets.map { #"{"name":"\#($0)","browser_download_url":"https://example.com/\#($0)"}"# }
        let b = body.replacingOccurrences(of: "\n", with: "\\n")
        return Data(#"{"tag_name":"\#(tag)","name":"Hunch 1.0.3","body":"\#(b)","html_url":"https://example.com/r","draft":\#(draft),"prerelease":\#(pre),"assets":[\#(a.joined(separator: ","))]}"#.utf8)
    }

    @Test func parsesGitHubLatestRelease() throws {
        let r = try ReleaseInfo.parse(gitHubJSON: json(assets: ["notes.txt", "Hunch-1.0.3.dmg"]))
        #expect(r.version == v("1.0.3"))
        #expect(r.dmgURL.lastPathComponent == "Hunch-1.0.3.dmg")
        #expect(r.title == "Hunch 1.0.3")
    }

    @Test func refusesDraftsPrereleasesAndMissingDMG() {
        #expect(throws: ReleaseInfo.ParseError.draftOrPrerelease) { try ReleaseInfo.parse(gitHubJSON: json(pre: true)) }
        #expect(throws: ReleaseInfo.ParseError.draftOrPrerelease) { try ReleaseInfo.parse(gitHubJSON: json(draft: true)) }
        #expect(throws: ReleaseInfo.ParseError.noDMG) { try ReleaseInfo.parse(gitHubJSON: json(assets: ["a.zip"])) }
        #expect(throws: ReleaseInfo.ParseError.badTag("nightly")) { try ReleaseInfo.parse(gitHubJSON: json(tag: "nightly")) }
        #expect(throws: ReleaseInfo.ParseError.notJSON) { try ReleaseInfo.parse(gitHubJSON: Data("<html>".utf8)) }
    }

    @Test func whatsNewIsTheSectionUnderItsHeading() {
        let notes = "## What\u{2019}s new\n- Quick Start\n- Faster first suggestion\n\nMore on the [Updates page](x).\n\n## Install\n1. Open the DMG"
        #expect(ReleaseInfo.whatsNewSection(notes) == "- Quick Start\n- Faster first suggestion\n\nMore on the [Updates page](x).")
        #expect(ReleaseInfo.whatsNewSection("  just text \n") == "just text")
    }

    @Test func newerReleaseIsOfferedSameIsUpToDate() throws {
        let r = try ReleaseInfo.parse(gitHubJSON: json())
        #expect(UpdatePolicy.compare(current: v("1.0.2"), latest: r) == .available(r))
        #expect(UpdatePolicy.compare(current: v("1.0.3"), latest: r) == .upToDate(current: v("1.0.3")))
        #expect(UpdatePolicy.compare(current: v("1.1"), latest: r) == .upToDate(current: v("1.1")))
    }

    @Test func automaticCheckIsDueOnceADay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(UpdatePolicy.isDue(lastCheck: nil, now: now))
        #expect(!UpdatePolicy.isDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        #expect(UpdatePolicy.isDue(lastCheck: now.addingTimeInterval(-86_400), now: now))
        #expect(UpdatePolicy.isDue(lastCheck: now.addingTimeInterval(3600), now: now))
    }

    @Test func downloadedBundleMustBeTheOfferedVersion() {
        #expect(UpdatePolicy.acceptsDownloaded(bundleVersion: "1.0.3", offered: v("1.0.3"), current: v("1.0.2")))
        #expect(!UpdatePolicy.acceptsDownloaded(bundleVersion: "1.0.2", offered: v("1.0.3"), current: v("1.0.2")))
        #expect(!UpdatePolicy.acceptsDownloaded(bundleVersion: "1.0.1", offered: v("1.0.1"), current: v("1.0.2")))
        #expect(!UpdatePolicy.acceptsDownloaded(bundleVersion: nil, offered: v("1.0.3"), current: v("1.0.2")))
    }

    @Test func dateSuffixedTagReadsAsItsVersion() throws {
        #expect(v("v1.0.3-2026-11-29") == v("1.0.3"))
        #expect(try ReleaseInfo.parse(gitHubJSON: json(tag: "v1.0.3-2026-11-29")).version == v("1.0.3"))
        #expect(AppVersion("1.0.3-2026-11") == nil)
    }

    @Test func newerDownloadThanOfferedIsTaken() {
        #expect(UpdatePolicy.acceptsDownloaded(bundleVersion: "1.0.4", offered: v("1.0.3"), current: v("1.0.2")))
    }
}
