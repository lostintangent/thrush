#if os(macOS)
import AppKit
import QuartzCore
import Thrush

/// What the Mac checks share: starting the one the runner asked for, and waiting on the terminal's window.
extension E2EHost {
    /// Starts the check the runner asked for, which writes what it found and quits the app.
    func startCheck(of window: NSWindow) {
        if let file = options.windowLifecycle {
            let probe = MacWindowLifecycleProbe(self, window, folder: file.deletingLastPathComponent())
            report(to: file) { try await probe.run() }
        } else if let file = options.echo {
            let probe = MacEchoProbe(self, window)
            report(to: file) { try await probe.run() }
        }
    }

    private func report(to file: URL, _ check: @escaping @MainActor () async throws -> some Encodable) {
        Task {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try await encoder.encode(check()).write(to: file, options: .atomic)
                NSApp.terminate(nil)
            } catch {
                FileHandle.standardError.write(Data("The check failed: \(error)\n".utf8))
                exit(EXIT_FAILURE)
            }
        }
    }

    /// Whether typing in `window` reaches the terminal.
    func hasKeyboard(in window: NSWindow) -> Bool {
        (window.firstResponder as? NSView)?.isDescendant(of: view) == true
    }

    /// Waits for `predicate`, failing once `seconds` pass. The default is long enough that only a hang fails.
    func wait(_ description: String, seconds: Double = 60, detail: @autoclosure () -> String = "",
              until predicate: () async -> Bool) async throws {
        let deadline = CACurrentMediaTime() + seconds
        while !(await predicate()) {
            guard CACurrentMediaTime() < deadline else {
                let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
                let shown = view.viewport.terminal
                throw Failure("\(description); frontmost=\(front), active=\(NSApp.isActive), "
                    + "visible=\(view.window?.isVisible == true), key=\(view.window?.isKeyWindow == true), "
                    + "generation=\(shown.map { String($0.generation) } ?? "none"), offset=\(view.viewport.offset), "
                    + "cursor row=\(shown.map { $0.text(inRow: $0.cursorRow) }.debugDescription) \(detail())")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Waits until the view's terminal has held still for `seconds`.
    func settle(_ seconds: Double = 1) async throws {
        var last = view.viewport.terminal?.generation, since = CACurrentMediaTime()
        try await wait("The screen must settle") {
            let now = view.viewport.terminal?.generation
            if now != last { (last, since) = (now, CACurrentMediaTime()) }
            return CACurrentMediaTime() - since >= seconds
        }
    }

    /// Brings the app forward with `window` key. macOS can refuse a background launch the front, and a hosted Mac can
    /// hand it to Finder once the app closes or minimizes its window. So the app then opens its own bundle, which
    /// Launch Services brings forward as it does any app it opens.
    func bringForward(_ window: NSWindow) async throws {
        let start = CACurrentMediaTime()
        var reopened = false
        try await wait("The window must open and take the keyboard") {
            if window.isVisible, window.isKeyWindow, NSApp.isActive, view.window != nil { return true }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            if !reopened, CACurrentMediaTime() - start > 2, !NSApp.isActive {
                reopened = true
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
            }
            return false
        }
    }
}
#endif
