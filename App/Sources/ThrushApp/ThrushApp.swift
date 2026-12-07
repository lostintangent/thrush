import AppKit
import SwiftUI

package struct ThrushApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    package init() {}

    package var body: some Scene {
        // The workspace opens and restores its windows itself, with their terminals, so the app's only scene is its
        // Settings window, which carries its menus.
        Settings { SettingsView() }
            .commands { WorkspaceCommands() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Thrush's tabs live in its own strip, so a window never joins another as a system tab.
        NSWindow.allowsAutomaticWindowTabbing = false
        // A click on a notification can be what launches the app, so it listens before launch ends.
        Notifications.shared.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Workspace.shared.launch()
        Server.start()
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

    func applicationWillResignActive(_ notification: Notification) {
        Workspace.shared.save()
    }

    /// New Window and New Tab, then the favorites and the pages and folders opened last, as New Tab's menu lists them.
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
        if let window = workspace.mainWindow ?? workspace.windows.last {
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
        let window = workspace.mainWindow ?? workspace.windows.last
        workspace.open(location, in: window)
        if let window { workspace.show(window) }
        NSApp.activate()
    }
}
