import AppKit
import CoreText
import SwiftUI
import Testing
@testable import ThrushApp

@MainActor struct TerminalSettingsTests {
    @Test func theFamilyPickerListsOnlyMonospacedFontsWithLetters() throws {
        let symbols = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Resources/Fonts/SymbolsNerdFontMono-Regular.ttf").standardizedFileURL
        CTFontManagerRegisterFontsForURL(symbols as CFURL, .process, nil)
        defer { CTFontManagerUnregisterFontsForURL(symbols as CFURL, .process, nil) }

        let families = TerminalSettings.monospacedFamilies()
        #expect(families.contains("Menlo") && families.contains("Monaco"))
        #expect(!families.contains("Helvetica"), "A proportional font draws a ragged grid.")
        #expect(!families.contains("Symbols Nerd Font Mono"), "The app's icon font has no letters to type in.")
    }

    @Test func settingsOpenWithNothingFocused() async throws {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!(window.firstResponder is NSText), "A stray key would change the size every terminal draws.")
    }
}
