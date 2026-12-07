import AppKit
import Security

/// Keeps Thrush for Mac up to date from Thrush's releases on GitHub. It looks when the app opens and once a day,
/// downloads a newer app in the background and puts it in this one's place as the app quits, so the next launch is the
/// new version. Nothing asks and no window opens.
///
/// It installs only an app that satisfies this one's designated requirement, so a release can't be swapped for an app
/// someone else signed. A build signed ad hoc, as a developer's is, requires its own hash, so it never updates itself.
@MainActor @Observable final class Updater {
    static let shared = Updater()

    struct Release: Equatable {
        var version: String
        /// The release's page, with its notes.
        var notes: URL
        /// Where its Thrush.zip downloads from.
        var app: URL
    }

    /// The release whose app is downloaded and checked, which installs as the app quits.
    private(set) var ready: Release?
    @ObservationIgnored private var staged: URL?
    @ObservationIgnored private var downloading: (version: String, task: Task<Void, Never>)?
    /// Whether the app opens again once it has quit and installed the update.
    @ObservationIgnored private var relaunches = false

    /// The running version, such as 0.14.0.
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    /// Where the latest release is listed, or the `updates` default's feed, for tests.
    static let feed = UserDefaults.standard.string(forKey: "updates").flatMap(URL.init(string:))
        ?? URL(string: "https://api.github.com/repos/lostintangent/thrush/releases/latest")!
    private static let folder = URL.cachesDirectory
        .appending(path: (Bundle.main.bundleIdentifier ?? "Thrush") + "/Update", directoryHint: .isDirectory)

    /// Why this copy of the app can't replace itself, or nil when it can.
    static let obstacle: String? = {
        var code: SecCode?, signing: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &signing) == errSecSuccess, let signing,
              SecCodeCopySigningInformation(signing, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [Any],
              !certificates.isEmpty else {
            return "It's signed for this Mac alone. Thrush from its releases on GitHub updates itself."
        }
        guard FileManager.default.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent()
            .path(percentEncoded: false)) else { return "Thrush can't write to the folder it's in." }
        return nil
    }()

    /// Looks for a newer release as the app opens and once a day after.
    func start() {
        guard Self.obstacle == nil else { return }
        Task {
            while true {
                _ = try? await check()
                try? await Task.sleep(for: .seconds(24 * 60 * 60))
            }
        }
    }

    /// Check for Updates: the system's alert says whether Thrush is up to date, or that a newer one is downloading.
    func checkNow() {
        Task {
            let alert = NSAlert()
            if let obstacle = Self.obstacle {
                alert.messageText = "This copy of Thrush doesn't update itself"
                alert.informativeText = obstacle
            } else {
                do {
                    if let release = try await check() {
                        alert.messageText = "Thrush \(Self.name(release.version)) is downloading"
                        alert.informativeText = "It installs when you quit."
                    } else {
                        alert.messageText = "Thrush is up to date"
                        alert.informativeText = "Version \(Self.name(Self.version))"
                    }
                } catch {
                    alert.messageText = "Thrush couldn't check for updates"
                    alert.informativeText = error.localizedDescription
                }
            }
            alert.runModal()
        }
    }

    /// Restart to Update: quits as Quit does, keeping every terminal, and opens again as the new version.
    func restart() {
        relaunches = true
        NSApp.terminate(nil)
    }

    /// Puts the downloaded app in this one's place as the app quits, and after Restart to Update opens it once this
    /// process has ended. It checks the app again first, since the folder it waits in isn't guarded as an installed
    /// app is.
    func install() {
        guard let staged, let ready, let requirement = Self.requirement(),
              Self.accepts(staged, version: ready.version, requirement: requirement) else { return }
        let bundle = Bundle.main.bundleURL
        do {
            _ = try FileManager.default.replaceItemAt(bundle, withItemAt: staged)
        } catch {
            FileHandle.standardError.write(Data("Thrush couldn't install its update: \(error)\n".utf8))
            return
        }
        try? FileManager.default.removeItem(at: Self.folder)
        if relaunches { Self.open(bundle, after: getpid()) }
    }

    /// Finds the latest release and, when it's newer than this app and isn't downloading yet, downloads it. Returns
    /// it, or nil when this app is the latest.
    private func check() async throws -> Release? {
        var request = URLRequest(url: Self.feed)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode ?? 200 == 200 else { throw URLError(.badServerResponse) }
        guard let release = Self.release(from: data), Self.isNewer(release.version, than: Self.version) else {
            return nil
        }
        if release != ready, downloading?.version != release.version { download(release) }
        return release
    }

    private func download(_ release: Release) {
        downloading?.task.cancel()
        let task = Task {
            let folder = Self.folder.appending(path: release.version, directoryHint: .isDirectory)
            let app = folder.appending(path: "Thrush.app", directoryHint: .isDirectory)
            defer { if downloading?.version == release.version { downloading = nil } }
            do {
                try? FileManager.default.removeItem(at: folder)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let (zip, _) = try await URLSession.shared.download(from: release.app)
                defer { try? FileManager.default.removeItem(at: zip) }
                try await Self.unpack(zip, into: folder, version: release.version)
            } catch {
                FileHandle.standardError.write(Data("Thrush couldn't download \(release.version): \(error)\n".utf8))
                return
            }
            if let staged, staged != app { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
            staged = app
            ready = release
            Notifications.shared.announce(update: Self.name(release.version))
        }
        downloading = (release.version, task)
    }

    // MARK: Rules

    /// The latest release in GitHub's form, when it has the app.
    static func release(from data: Data) -> Release? {
        struct Feed: Decodable {
            struct Asset: Decodable {
                var name: String
                var browserDownloadUrl: URL
            }
            var tagName: String
            var htmlUrl: URL
            var assets: [Asset]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let feed = try? decoder.decode(Feed.self, from: data),
              let app = feed.assets.first(where: { $0.name == "Thrush.zip" }) else { return nil }
        return Release(version: String(feed.tagName.trimmingPrefix("v")), notes: feed.htmlUrl, app: app.browserDownloadUrl)
    }

    /// Whether one version comes after another, part by part, so 0.14.0 follows 0.13.2 and 0.10 follows 0.9.
    static func isNewer(_ version: String, than other: String) -> Bool {
        let (parts, others) = (version.split(separator: ".").map { Int($0) ?? 0 },
                               other.split(separator: ".").map { Int($0) ?? 0 })
        for index in 0..<max(parts.count, others.count) {
            let (part, otherPart) = (parts.indices.contains(index) ? parts[index] : 0,
                                     others.indices.contains(index) ? others[index] : 0)
            if part != otherPart { return part > otherPart }
        }
        return false
    }

    /// A version as people read it, without a last part of 0, so 0.14.0 is Thrush 0.14.
    static func name(_ version: String) -> String {
        version.hasSuffix(".0") && version.count(where: { $0 == "." }) == 2 ? String(version.dropLast(2)) : version
    }

    /// The release notes of the running version, which What's New opens.
    static var notes: URL {
        URL(string: "https://github.com/lostintangent/thrush/releases/tag/v\(version)")!
    }

    /// Whether an app is one this app may become: the release's version, signed so that it satisfies `requirement`,
    /// with every file as it was signed.
    nonisolated static func accepts(_ app: URL, version: String, requirement: SecRequirement) -> Bool {
        let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))
        var code: SecStaticCode?
        guard info?["CFBundleShortVersionString"] as? String == version,
              SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    /// This app's designated requirement, which an update must satisfy.
    nonisolated static func requirement() -> SecRequirement? {
        var code: SecCode?, signing: SecStaticCode?, requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &signing) == errSecSuccess, let signing,
              SecCodeCopyDesignatedRequirement(signing, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    // MARK: Effects

    /// Unpacks a release's app into `folder`, checks it against this app's requirement, and lets it open without the
    /// system asking about a download, since it's checked.
    private nonisolated static func unpack(_ zip: URL, into folder: URL, version: String) async throws {
        try await Task.detached {
            let ditto = Process()
            ditto.executableURL = URL(filePath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", zip.path(percentEncoded: false), folder.path(percentEncoded: false)]
            try ditto.run()
            ditto.waitUntilExit()
            let app = folder.appending(path: "Thrush.app", directoryHint: .isDirectory)
            guard ditto.terminationStatus == 0, let requirement = requirement(),
                  accepts(app, version: version, requirement: requirement) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: app.path(percentEncoded: false)])
            }
            let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?.allObjects ?? []
            for case let file as URL in [app] + files {
                removexattr(file.path(percentEncoded: false), "com.apple.quarantine", XATTR_NOFOLLOW)
            }
        }.value
    }

    /// Opens an app once a process has ended, from a shell of its own session, so it outlives the app that quits.
    private static func open(_ app: URL, after process: Int32) {
        let script = "while kill -0 \"$0\" 2> /dev/null; do sleep 0.1; done; exec /usr/bin/open \"$1\""
        let arguments = ["/bin/sh", "-c", script, String(process), app.path(percentEncoded: false)]
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var shell: pid_t = 0
        posix_spawn(&shell, "/bin/sh", nil, &attributes, &argv, environ)
    }
}
