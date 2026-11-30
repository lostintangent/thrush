import SwiftUI

@main
struct Sample: App {
    var body: some Scene {
        WindowGroup { ShellWindow() }
            .defaultSize(width: 670, height: 470)
            #if os(macOS)
            .windowToolbarStyle(.unifiedCompact)
            #endif
    }
}
