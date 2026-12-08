import AppKit
import SwiftUI

package struct ThrushApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    package init() {}

    package var body: some Scene {
        // The workspace opens and restores its windows itself, with their terminals, and Settings is a list in each
        // window, so the app's only scene is an empty Settings scene, which carries its menus.
        Settings { EmptyView() }
            .commands { WorkspaceCommands() }
    }

    /// The folder in Application Support where the app saves its windows and the server its address. Only the user
    /// can open it, since the address holds the server's secret.
    nonisolated static let folder: URL = {
        let folder = URL.applicationSupportDirectory
            .appending(path: Bundle.main.bundleIdentifier ?? "Thrush", directoryHint: .isDirectory)
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path(percentEncoded: false))
        return folder
    }()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Thrush's tabs live in its own strip, so a window never joins another as a system tab.
        NSWindow.allowsAutomaticWindowTabbing = false
        // A theme with only a dark appearance gives the windows theirs before the first one draws.
        Gallery.shared.showAppearance()
        // A click on a notification can be what launches the app, so it listens before launch ends.
        Notifications.shared.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Workspace.shared.launch()
        QuickTerminal.shared.start()
        SecureKeyboardEntry.shared.start()
        Server.start()
        Updater.shared.start()
        NSApp.servicesProvider = self
    }

    /// Folders dropped on the Dock icon, or opened with Thrush, each open a tab. A file opens nothing, so nothing
    /// dropped is ever run.
    func application(_ application: NSApplication, open urls: [URL]) {
        let folders = urls.filter(Self.isFolder)
        guard !folders.isEmpty else { return }
        Workspace.shared.openTabs(in: folders)
        NSApp.activate()
    }

    /// Finder's New Thrush Tab Here opens a tab in each folder, or in a file's folder.
    @MainActor @objc func newTabHere(_ pasteboard: NSPasteboard, userData: String?,
                                     error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        let folders = (urls ?? []).map { Self.isFolder($0) ? $0 : $0.deletingLastPathComponent() }
        guard !folders.isEmpty else { return }
        Workspace.shared.openTabs(in: folders)
        NSApp.activate()
    }

    /// Whether a URL is a folder a person opens, following a link to one, so a tab opens at the path as it was
    /// given. A package such as an app or an Xcode project is a file to a person, so it isn't one.
    static func isFolder(_ url: URL) -> Bool {
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, Workspace.shared.windows.isEmpty else { return true }
        Workspace.shared.newWindow()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await Workspace.shared.quit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        Updater.shared.install()
    }

    func applicationWillResignActive(_ notification: Notification) {
        Workspace.shared.save()
    }

    /// New Window and New Tab, then the favorites and the pages and folders opened last, as New Tab's list shows them.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let workspace = Workspace.shared
        let menu = NSMenu()
        for (title, symbol, action) in [("New Window", Symbol.newWindow, #selector(newWindow)),
                                        ("New Tab", Symbol.newTab, #selector(newTab))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.image = Symbol.image(symbol)
            menu.addItem(item)
        }
        for locations in [workspace.favorites, workspace.lastOpened] where !locations.isEmpty {
            menu.addItem(.separator())
            for location in locations {
                let item = NSMenuItem(title: location.text, action: #selector(open(_:)), keyEquivalent: "")
                item.image = Symbol.image(Symbol.of(location))
                item.representedObject = location
                menu.addItem(item)
            }
        }
        for item in menu.items { item.target = self }
        return menu
    }

    @MainActor @objc private func newWindow() {
        Workspace.shared.newWindow()
        NSApp.activate()
    }

    @MainActor @objc private func newTab() {
        let workspace = Workspace.shared
        if let window = workspace.front ?? workspace.windows.last {
            workspace.newTab(in: window)
            workspace.show(window)
        } else {
            workspace.newWindow()
        }
        NSApp.activate()
    }

    @MainActor @objc private func open(_ item: NSMenuItem) {
        guard let location = item.representedObject as? Location else { return }
        let workspace = Workspace.shared
        let window = workspace.front ?? workspace.windows.last
        workspace.open(location, in: window)
        if let window { workspace.show(window) }
        NSApp.activate()
    }
}
