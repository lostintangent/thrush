import SwiftUI
import Thrush

/// A window's strip over its tabs' splits, on the system's material. Every tab stays in the hierarchy, so a hidden
/// tab's terminals stay current, and only the selected one shows and takes clicks. A window opens with only its
/// selected tab, so it shows and takes keys without waiting for every tab it restores, and the hidden tabs join after
/// it, each in a turn of its own.
struct WindowContent: View {
    let window: Window
    let controller: WindowController
    /// The hidden tabs that have joined the hierarchy since the window opened, or nil once every tab has.
    @State private var joined: Set<UUID>? = []

    var body: some View {
        let tab = window.selectedTab
        ZStack(alignment: .top) {
            WindowMaterial()
            // Each canvas runs up under the strip, and the terminal keeps its grid below it.
            ZStack {
                ForEach(window.tabs.filter { $0.id == window.selection || (joined?.contains($0.id) ?? true) }) { tab in
                    let isSelected = tab.id == window.selection
                    SplitsView(window: window, tab: tab, isActive: isSelected, controller: controller)
                        // A tab draws as one group, so its views keep a container of their own as it hides and
                        // shows. Without one, each change of opacity moves them into or out of a container, and
                        // every move lays out the window again.
                        .compositingGroup()
                        // The canvas changes in the frame the selection does, even inside a motion's animation.
                        .animation(nil) { $0.opacity(isSelected ? 1 : 0) }
                        .allowsHitTesting(isSelected)
                        .accessibilityHidden(!isSelected)
                        .zIndex(isSelected ? 1 : 0)
                        .transition(.identity)
                }
            }
            Strip(window: window, motion: controller.strip, controller: controller)
        }
        .ignoresSafeArea()
        .task {
            joined?.insert(window.selection)
            for tab in window.tabs where joined?.contains(tab.id) == false {
                // A key or a frame waits for one tab at most. A window that closes stops adding them.
                guard (try? await Task.sleep(for: .milliseconds(1))) != nil else { return }
                joined?.insert(tab.id)
            }
            joined = nil
        }
        // A tab shown before its turn stays once it hides again.
        .onChange(of: window.selection) { _, selection in joined?.insert(selection) }
        .navigationTitle(tab.title)
        .onChange(of: FocusTarget(tab: tab.id, split: tab.focus), initial: true) { _, target in
            controller.focus(target.split)
        }
    }

    private struct FocusTarget: Equatable {
        let tab: UUID
        let split: UUID
    }
}

extension Workspace {
    /// What's typed in the ⌘L field.
    enum Entry: Equatable {
        case folder(URL)
        case address(URL)
        case command(String)
    }

    /// Reads the field's text as a folder that's there, then as an address, and otherwise as a command, so `ls` and
    /// `npm test` run and `github.com` and `localhost:5173` load.
    static func entry(_ text: String) -> Entry? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let folder = folder(from: trimmed) { return .folder(folder) }
        if let address = address(from: trimmed) { return .address(address) }
        return .command(trimmed)
    }

    /// The page an address names. Without a scheme, its host must be a local server, an IP, carry a port or end in a
    /// top-level domain, and it loads over http from a local server or an IP and over https from the rest.
    private static func address(from entry: String) -> URL? {
        guard !entry.contains(" ") else { return nil }
        if let url = URL(string: entry), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            return url
        }
        guard let url = URL(string: "http://" + entry), let host = url.host(percentEncoded: false) else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let isIP = labels.count == 4 && labels.allSatisfy { UInt8($0) != nil }
        if isLocal(url) || isIP { return url }
        let isDomain = labels.count > 1 && labels.allSatisfy { !$0.isEmpty }
            && labels.last!.count > 1 && labels.last!.allSatisfy(\.isLetter)
        guard isDomain || url.port != nil else { return nil }
        return URL(string: "https://" + entry)
    }

    /// The folder an entry names when it's a path, from the root or from home, to a folder that's there.
    private static func folder(from entry: String) -> URL? {
        guard entry.hasPrefix("/") || entry.hasPrefix("~") else { return nil }
        let path = (entry as NSString).expandingTildeInPath
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }
}
