import Foundation
import SwiftUI
import Thrush

// Command Line Tools lack SwiftUI's @State macro, so the window holds an ObservableObject.
@MainActor final class WindowModel: ObservableObject {
    /// ThrushServer listens on 127.0.0.1:9138, and launching with `-server URL` points the app elsewhere.
    static let server = UserDefaults.standard.string(forKey: "server").flatMap(URL.init(string:))
        ?? URL(string: "http://127.0.0.1:9138")!

    @Published private(set) var session = WindowModel.newSession()

    func newShell() { session = Self.newSession() }

    private static func newSession() -> TerminalSession { TerminalSession(server: server, id: UUID().uuidString) }
}

struct ShellWindow: View {
    @StateObject private var model = WindowModel()

    var body: some View {
        NavigationStack {
            TerminalView(model.session)
                .navigationTitle(model.session.title.isEmpty ? "Terminal" : model.session.title)
                .toolbar {
                    // The spacer keeps the Mac toolbar while the shell runs, so New Shell doesn't take a row from the grid.
                    ToolbarSpacer(.flexible)
                    if model.session.state == .closed {
                        ToolbarItem { Button("New Shell", action: model.newShell) }
                    }
                }
                #if os(iOS)
                // The terminal fills the screen until the shell ends and the bar offers New Shell.
                .toolbarVisibility(model.session.state == .closed ? .visible : .hidden, for: .navigationBar)
                #endif
        }
    }
}
