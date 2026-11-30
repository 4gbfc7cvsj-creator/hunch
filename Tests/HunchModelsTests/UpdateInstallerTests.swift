import Foundation
import HunchCore
import Testing
@testable import HunchModels

/// Builds tiny ad-hoc-signed bundles and DMGs in a temp folder; nothing outside it is touched.
@Suite(.serialized) struct UpdateInstallerTests {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hunch-update-tests-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// A minimal app bundle (a copy of /usr/bin/true as its executable), ad-hoc signed unless `sign` is false.
    private func bundle(_ folder: String, version: String, sign: Bool = true, marker: String = "") throws -> URL {
        let app = root.appendingPathComponent(folder).appendingPathComponent("Hunch.app")
        let macos = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macos.appendingPathComponent("Hunch"))
        let plist: NSDictionary = ["CFBundleExecutable": "Hunch", "CFBundleIdentifier": "local.hunch.test\(marker)",
                                   "CFBundleShortVersionString": version, "CFBundlePackageType": "APPL"]
        plist.write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true)
        if sign { try UpdateInstaller.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path]) }
        return app
    }

    private func dmg(of app: URL) throws -> URL {
        let out = root.appendingPathComponent("\(UUID().uuidString.prefix(6)).dmg")
        try UpdateInstaller.run("/usr/bin/hdiutil", ["create", "-quiet", "-fs", "HFS+", "-srcfolder",
                                                     app.deletingLastPathComponent().path, "-format", "UDZO", out.path])
        return out
    }

    private func version(at app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    @Test func signatureCheckAcceptsItsOwnRequirementAndRefusesAnother() throws {
        let a = try bundle("a", version: "1.0.0")
        let b = try bundle("b", version: "1.0.0", marker: "b")
        let reqA = try CodeSignatureCheck.designatedRequirement(ofBundleAt: a)
        try CodeSignatureCheck.validate(bundleAt: a, against: reqA)
        #expect(throws: CodeSignatureCheck.Failure.self) { try CodeSignatureCheck.validate(bundleAt: b, against: reqA) }
        let apple = try #require(CodeSignatureCheck.requirement("anchor apple"))
        #expect(throws: CodeSignatureCheck.Failure.self) { try CodeSignatureCheck.validate(bundleAt: a, against: apple) }
    }

    @Test func unsignedBundleIsRefused() throws {
        let u = try bundle("u", version: "1.0.0", sign: false)
        let any = try #require(CodeSignatureCheck.requirement("identifier \"local.hunch.test\""))
        #expect(throws: CodeSignatureCheck.Failure.self) { try CodeSignatureCheck.validate(bundleAt: u, against: any) }
    }

    @Test func installsASameSignedNewerBundle() throws {
        let installed = try bundle("installed", version: "1.0.2")
        let new = try bundle("new", version: "1.0.3")
        let req = try CodeSignatureCheck.designatedRequirement(ofBundleAt: new)
        try UpdateInstaller.install(dmg: dmg(of: new), destination: installed, requirement: req,
                                    offered: AppVersion("1.0.3")!, current: AppVersion("1.0.2")!)
        #expect(version(at: installed) == "1.0.3")
        try CodeSignatureCheck.validate(bundleAt: installed, against: req)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path)
        #expect(leftovers == ["Hunch.app"])
    }

    @Test func differentlySignedDownloadLeavesTheAppAlone() throws {
        let installed = try bundle("installed2", version: "1.0.2")
        let other = try bundle("other", version: "1.0.3", marker: "x")
        let req = try CodeSignatureCheck.designatedRequirement(ofBundleAt: installed)
        #expect(throws: UpdateInstaller.Failure.self) {
            try UpdateInstaller.install(dmg: dmg(of: other), destination: installed, requirement: req,
                                        offered: AppVersion("1.0.3")!, current: AppVersion("1.0.2")!)
        }
        #expect(version(at: installed) == "1.0.2")
    }

    @Test func olderDownloadIsRefused() throws {
        let installed = try bundle("installed3", version: "1.0.2")
        let old = try bundle("old", version: "1.0.1")
        let req = try CodeSignatureCheck.designatedRequirement(ofBundleAt: old)
        #expect(throws: UpdateInstaller.Failure.version(found: "1.0.1", offered: "1.0.3")) {
            try UpdateInstaller.install(dmg: dmg(of: old), destination: installed, requirement: req,
                                        offered: AppVersion("1.0.3")!, current: AppVersion("1.0.2")!)
        }
        #expect(version(at: installed) == "1.0.2")
    }

    @Test func stagedCopyFailingTheCheckLeavesTheAppAndNoStaging() throws {
        let installed = try bundle("installed4", version: "1.0.2")
        let other = try bundle("other4", version: "1.0.3", marker: "y")
        let req = try CodeSignatureCheck.designatedRequirement(ofBundleAt: installed)
        #expect(throws: UpdateInstaller.Failure.self) {
            try UpdateInstaller.replace(installed, with: other, requirement: req)
        }
        #expect(version(at: installed) == "1.0.2")
        let left = try FileManager.default.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path)
        #expect(left == ["Hunch.app"])
    }

    @Test func symlinkedAppInTheImageIsRefused() throws {
        let real = try bundle("real", version: "1.0.3")
        let image = root.appendingPathComponent("image")
        try FileManager.default.createDirectory(at: image, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: image.appendingPathComponent("Hunch.app"), withDestinationURL: real)
        #expect(throws: UpdateInstaller.Failure.noApp) { try UpdateInstaller.findApp(in: image, named: "Hunch.app") }
    }

    @Test func findAppTakesTheOnlyAppOrNone() throws {
        let one = root.appendingPathComponent("one")
        try FileManager.default.createDirectory(at: one.appendingPathComponent("Other.app"), withIntermediateDirectories: true)
        #expect(try UpdateInstaller.findApp(in: one, named: "Hunch.app").lastPathComponent == "Other.app")
        try FileManager.default.createDirectory(at: one.appendingPathComponent("Third.app"), withIntermediateDirectories: true)
        #expect(throws: UpdateInstaller.Failure.noApp) { try UpdateInstaller.findApp(in: one, named: "Hunch.app") }
    }

    @Test func leftoverStagingIsRemoved() throws {
        let installed = try bundle("installed5", version: "1.0.2")
        let folder = installed.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".Hunch.app.update-abcd1234"),
                                                withIntermediateDirectories: true)
        #expect(UpdateInstaller.removeLeftovers(nextTo: installed) == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Hunch.app"])
    }

    @Test func notAnImageFailsToMountAndLeavesNoMountPoint() throws {
        let fake = root.appendingPathComponent("fake.dmg")
        try Data("not an image".utf8).write(to: fake)
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("hunch-update-") && !$0.hasPrefix("hunch-update-tests") })
        #expect(throws: UpdateInstaller.Failure.self) { _ = try UpdateInstaller.attach(fake) }
        let after = Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("hunch-update-") && !$0.hasPrefix("hunch-update-tests") })
        #expect(after == before)
    }

    @Test func stalledToolIsStopped() throws {
        let start = Date()
        #expect(throws: (any Error).self) { try UpdateInstaller.run("/bin/sleep", ["30"], timeout: 1) }
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func adHocCopyCantTakeUpdates() throws {
        let a = try bundle("adhoc", version: "1.0.0")
        let req = try CodeSignatureCheck.designatedRequirement(ofBundleAt: a)
        #expect(!CodeSignatureCheck.acceptsOtherBuilds(req))
        let named = try #require(CodeSignatureCheck.requirement("identifier \"local.hunch.app\" and certificate leaf = H\"0123456789abcdef0123456789abcdef01234567\""))
        #expect(CodeSignatureCheck.acceptsOtherBuilds(named))
    }
}
