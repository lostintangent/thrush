import Foundation
import Security
import Testing
@testable import ThrushApp

@MainActor struct UpdaterTests {
    @Test func theLatestReleaseOffersItsAppAndNotes() throws {
        let feed = """
            {"tag_name": "v0.14.0", "html_url": "https://github.com/lostintangent/thrush/releases/tag/v0.14.0",
             "assets": [{"name": "thrush-wasm.tgz", "browser_download_url": "https://example.com/thrush-wasm.tgz"},
                        {"name": "Thrush.zip", "browser_download_url": "https://example.com/Thrush.zip"}]}
            """
        let release = try #require(Updater.release(from: Data(feed.utf8)))
        #expect(release.version == "0.14.0")
        #expect(release.app == URL(string: "https://example.com/Thrush.zip"))
        #expect(release.notes.absoluteString.hasSuffix("/releases/tag/v0.14.0"))
        let library = feed.replacingOccurrences(of: "Thrush.zip", with: "Thrush.dmg")
        #expect(Updater.release(from: Data(library.utf8)) == nil, "A release without the app's zip has nothing to install.")
    }

    @Test func versionsCompareByEachPartAsANumber() {
        #expect(Updater.isNewer("0.14.0", than: "0.13.2"))
        #expect(Updater.isNewer("0.10", than: "0.9.9"))
        #expect(Updater.isNewer("0.13.1", than: "0.13"))
        #expect(!Updater.isNewer("0.13.0", than: "0.13"))
        #expect(!Updater.isNewer("0.12.9", than: "0.13.0"))
        #expect(Updater.name("0.14.0") == "0.14" && Updater.name("0.14.1") == "0.14.1")
    }

    @Test func onlyTheReleasesVersionSignedToTheRequirementIsAccepted() throws {
        let folder = URL.temporaryDirectory.appending(path: "thrush-updater-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try Self.app(at: folder.appending(path: "A/Thrush.app"), version: "0.14.0")
        let other = try Self.app(at: folder.appending(path: "B/Thrush.app"), version: "0.14.0", note: "other")
        var code: SecStaticCode?, requirement: SecRequirement?
        #expect(SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess)
        #expect(SecCodeCopyDesignatedRequirement(try #require(code), [], &requirement) == errSecSuccess)
        let required = try #require(requirement)

        #expect(Updater.accepts(app, version: "0.14.0", requirement: required))
        #expect(!Updater.accepts(app, version: "0.15.0", requirement: required), "The app must be the release's version.")
        #expect(!Updater.accepts(other, version: "0.14.0", requirement: required), "An app signed apart from it isn't accepted.")
        try Data("changed".utf8).write(to: app.appending(path: "Contents/Resources/note"))
        #expect(!Updater.accepts(app, version: "0.14.0", requirement: required), "A file changed since signing fails.")
    }

    /// A small app signed ad hoc, whose designated requirement names its own hash.
    private static func app(at app: URL, version: String, note: String = "note") throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        try files.createDirectory(at: app.appending(path: "Contents/Resources"), withIntermediateDirectories: true)
        try files.copyItem(at: URL(filePath: "/bin/sleep"), to: app.appending(path: "Contents/MacOS/Thrush"))
        try Data(note.utf8).write(to: app.appending(path: "Contents/Resources/note"))
        let info: [String: Any] = ["CFBundleIdentifier": "dev.thrush.updater-test", "CFBundleExecutable": "Thrush",
                                   "CFBundleShortVersionString": version, "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Info.plist"))
        let codesign = Process()
        codesign.executableURL = URL(filePath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--sign", "-", app.path(percentEncoded: false)]
        codesign.standardError = FileHandle.nullDevice
        try codesign.run()
        codesign.waitUntilExit()
        #expect(codesign.terminationStatus == 0)
        return app
    }
}
