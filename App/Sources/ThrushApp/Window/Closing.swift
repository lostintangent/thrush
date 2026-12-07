import AppKit

extension WindowController {
    /// Closes something in the window, such as a split, a tab or several, at once when every terminal in it is at its
    /// prompt. When one is running a program, it asks first in the system's alert as a sheet on the window, unless the
    /// person said not to ask again. Close is the default, since ⇧⌘T brings a closed terminal back for a while.
    func close(_ splits: [Split], titled title: String, _ close: @escaping () -> Void) {
        guard let window, let alert = Self.alert(closing: splits, titled: title) else { return close() }
        // A sheet that's up already answers for the window.
        if window.attachedSheet == nil { ask(alert, on: window, then: close) }
    }

    /// Closes a split of the selected tab as ⌘W does, with its tab when it's the tab's last split and the window with the
    /// window's last tab.
    func close(_ split: Split) {
        guard model.selectedTab.splits[split.id] != nil else { return }
        model.selectedTab.focus = split.id
        close([split], titled: Self.closing(split.title)) { [model] in
            // The split may have closed on its own while the sheet asked, and focus moved on.
            if model.selectedTab.focused === split { Workspace.shared.close(in: model) }
        }
    }

    /// Asks before the window's close button or ⇧⌘W closes a window that's running a program.
    package func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender.attachedSheet == nil else { return false }
        let splits = model.tabs.flatMap(\.orderedSplits)
        guard let alert = Self.alert(closing: splits, titled: "Close this window?") else { return true }
        ask(alert, on: sender) { sender.close() }
        return false
    }

    private func ask(_ alert: NSAlert, on window: NSWindow, then close: @escaping () -> Void) {
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on { TerminalSettings().asksBeforeClosing = false }
            close()
        }
    }

    /// Asks before Quit and Close All Terminals ends every program that's running, with Close All drawn as
    /// destructive and Cancel as the default, because nothing brings those back.
    static func closeAll(in window: NSWindow?, _ close: @escaping () -> Void) {
        let workspace = Workspace.shared
        // The quick terminal's program ends with the rest.
        var splits = workspace.windows.flatMap { $0.tabs.flatMap(\.orderedSplits) }
        if let quick = workspace.quick { splits.append(quick) }
        let programs = splits.compactMap(\.program)
        guard !programs.isEmpty else { return close() }
        // A sheet that's up already answers for the window, this one included when ⌥⌘Q is pressed again.
        guard window?.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Quit and close every terminal?"
        alert.informativeText = running(programs) + " Closing ends them, and nothing brings them back."
        // An alert gives Return to its first button unless it's Cancel, which takes Esc instead. Here Cancel is the
        // default, so it takes Return, and Esc presses it too while the alert is up.
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        alert.addButton(withTitle: "Close All").hasDestructiveAction = true
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.window === alert.window else { return event }
            cancel.performClick(nil)
            return nil
        }
        let answer = { (response: NSApplication.ModalResponse) in
            escape.map(NSEvent.removeMonitor)
            if response == .alertSecondButtonReturn { close() }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: answer)
        } else {
            answer(alert.runModal())
        }
    }

    /// The alert that asks before closing splits whose terminals run a program, or nil when none does or the person
    /// said not to ask.
    private static func alert(closing splits: [Split], titled title: String) -> NSAlert? {
        let programs = splits.compactMap(\.program)
        guard !programs.isEmpty, TerminalSettings().asksBeforeClosing else { return nil }
        let seconds = Workspace.closedTerminalLifetime.components.seconds
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = running(programs) + (programs.count == 1
            ? " It keeps running for \(seconds) seconds, and ⇧⌘T brings it back until then."
            : " They keep running for \(seconds) seconds, and ⇧⌘T brings them back until then.")
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t ask again"
        return alert
    }

    /// What's still running, by name up to three, such as "vim is still running." or "vim, npm and 2 other programs
    /// are still running."
    static func running(_ programs: [String]) -> String {
        switch programs.count {
        case 1: "\(programs[0]) is still running."
        case 2: "\(programs[0]) and \(programs[1]) are still running."
        case 3: "\(programs[0]), \(programs[1]) and \(programs[2]) are still running."
        default: "\(programs[0]), \(programs[1]) and \(programs.count - 2) other programs are still running."
        }
    }

    /// The title that asks before closing a tab or split, by the title it shows.
    static func closing(_ title: String) -> String { "Close “\(title)”?" }
}
