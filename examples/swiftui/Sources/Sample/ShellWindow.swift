import Foundation
import SwiftUI
import Thrush

// Command Line Tools lack SwiftUI's @State macro, so the window holds an ObservableObject.
@MainActor final class WindowModel: ObservableObject {
    /// ThrushServer listens on 127.0.0.1:9138, and launching with `-server URL` points the app elsewhere.
    static let server = UserDefaults.standard.string(forKey: "server").flatMap(URL.init(string:))
        ?? URL(string: "http://127.0.0.1:9138")!

    @Published private(set) var session: TerminalSession?
    private var id: String?

    /// Opens the shell with this ID, unless the window already shows it.
    func open(_ id: String) {
        guard id != self.id else { return }
        self.id = id
        session = TerminalSession(server: Self.server, id: id)
    }
}

struct ShellWindow: View {
    // The window comes back to its shell when the app relaunches with its windows restored.
    @SceneStorage("shell") private var shellID = ""
    @StateObject private var model = WindowModel()

    var body: some View {
        NavigationStack {
            if let session = model.session {
                TerminalView(session)
                    .navigationTitle(session.title.isEmpty ? "Terminal" : session.title)
                    .toolbar {
                        // The spacer keeps the Mac toolbar while the shell runs, so New Shell doesn't take a row from the grid.
                        ToolbarSpacer(.flexible)
                        if session.status == .closed {
                            ToolbarItem { Button("New Shell") { shellID = UUID().uuidString } }
                        }
                    }
                    #if os(iOS)
                    // The terminal fills the screen until the shell ends and the bar offers New Shell.
                    .toolbarVisibility(session.status == .closed ? .visible : .hidden, for: .navigationBar)
                    #endif
            }
        }
        .onChange(of: shellID, initial: true) {
            let id = shellID.isEmpty ? UUID().uuidString : shellID
            shellID = id
            model.open(id)
        }
    }
}
