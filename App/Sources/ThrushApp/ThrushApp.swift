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
}
