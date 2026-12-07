import SwiftUI
import Thrush
import WebKit

/// A window's strip over its tabs' splits, on the system's material. Every tab stays in the hierarchy, so a hidden
/// tab's terminals stay current, and only the selected one shows and takes clicks.
struct WindowContent: View {
    let window: Window
    let controller: WindowController

    var body: some View {
        let tab = window.selectedTab
        ZStack(alignment: .top) {
            WindowMaterial()
            // Each canvas runs up under the strip, and the terminal keeps its grid below it.
            ZStack {
                ForEach(window.tabs) { tab in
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

extension WebPage {
    func goBack() {
        if let item = backForwardList.backList.last { load(item) }
    }

    func goForward() {
        if let item = backForwardList.forwardList.first { load(item) }
    }
}

extension Workspace {
    /// The page an address names, reading one without a scheme as http for a local server and https for the rest.
    static func address(from entry: String) -> URL? {
        let trimmed = entry.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            return url
        }
        guard let url = URL(string: "http://" + trimmed), url.host() != nil else { return nil }
        return isLocal(url) ? url : URL(string: "https://" + trimmed)
    }

    /// The folder an entry names when it's a path, from the root or from home, to a folder that's there.
    static func folder(from entry: String) -> URL? {
        let trimmed = entry.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("/") || trimmed.hasPrefix("~") else { return nil }
        let path = (trimmed as NSString).expandingTildeInPath
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }
}
