import Foundation
import SwiftUI

/// A page's address or a folder, as the location field opens them, with the title the page showed last.
struct Location: Codable, Hashable {
    let url: URL
    var title: String?

    /// The most recents the workspace keeps.
    static let recentsLimit = 50
    /// The most rows the field's list shows.
    static let listLimit = 8

    init(_ url: URL, title: String? = nil) {
        // A site's root reads the same with or without its slash, and a folder with or without its own.
        if url.isFileURL {
            self.url = URL(filePath: url.path(percentEncoded: false), directoryHint: .isDirectory).standardizedFileURL
        } else if var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.path.isEmpty {
            parts.path = "/"
            self.url = parts.url ?? url
        } else {
            self.url = url
        }
        self.title = title?.isEmpty == true ? nil : title
    }

    var isFolder: Bool { url.isFileURL }

    /// What the field shows for it: a page's address without its scheme, or a folder's path from home.
    var text: String {
        if isFolder {
            var path = url.path(percentEncoded: false)
            if path.count > 1, path.hasSuffix("/") { path.removeLast() }
            let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
            if path + "/" == home { return "~" }
            return path.hasPrefix(home) ? "~/" + path.dropFirst(home.count) : path
        }
        var text = url.absoluteString
        if let scheme = url.scheme, text.hasPrefix(scheme + "://") { text.removeFirst(scheme.count + 3) }
        if text.hasSuffix("/"), url.path() == "/", url.query() == nil, url.fragment() == nil { text.removeLast() }
        return text
    }

    /// Puts a location first among recents, once, keeping the title it had when this one has none.
    static func remembering(_ location: Location, in recents: [Location]) -> [Location] {
        var location = location
        if location.title == nil { location.title = recents.first { $0.url == location.url }?.title }
        return Array(([location] + recents.filter { $0.url != location.url }).prefix(recentsLimit))
    }

    /// The field's list for what's typed. With nothing typed it's the favorites and the five pages and folders opened
    /// last. Typing filters the favorites, then the local addresses the window's terminals printed, then the recents,
    /// the latest first, then the folders a path completes to, and puts first the rows that start with what's typed,
    /// which the field completes inline.
    static func list(for typed: String, favorites: [Location], localAddresses: [URL] = [],
                     recents: [Location]) -> [Location] {
        let others = recents.filter { recent in !favorites.contains { $0.url == recent.url } }
        guard !typed.isEmpty else { return favorites + others.prefix(5) }
        // A printed address that's also a recent shows the title its page had.
        let printed = localAddresses.map { url in
            let location = Location(url)
            return recents.first { $0.url == location.url } ?? location
        }
        var seen = Set<URL>()
        let rows = (favorites + printed + others + folders(completing: typed)).filter { location in
            guard seen.insert(location.url).inserted else { return false }
            return [location.text, location.url.absoluteString, location.title ?? ""].contains {
                $0.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
        let leading = rows.filter { $0.completes(typed) }
        return Array((leading + rows.filter { !$0.completes(typed) }).prefix(listLimit))
    }

    /// Whether the field can complete what's typed to this row's text.
    func completes(_ typed: String) -> Bool {
        text.range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// What the field shows once it completes what's typed to this row: the typing as it was, then the rest.
    func completion(of typed: String) -> String? {
        guard !typed.isEmpty, completes(typed) else { return nil }
        return typed + text.dropFirst(typed.count)
    }

    /// Whether the field's text names this row, as it does once it completes what's typed to it, whatever the case.
    func isNamed(by entry: String) -> Bool {
        text.compare(entry.trimmingCharacters(in: .whitespaces), options: [.caseInsensitive, .diacriticInsensitive])
            == .orderedSame
    }

    /// The folders a path names the start of, as Go to Folder completes them: the folders in its parent whose names
    /// start with its last part, by name, with hidden ones only once the part starts with a dot.
    static func folders(completing typed: String) -> [Location] {
        guard typed.hasPrefix("/") || typed.hasPrefix("~") else { return [] }
        let path = (typed as NSString).expandingTildeInPath
        let parent = typed.hasSuffix("/") ? path : (path as NSString).deletingLastPathComponent
        let start = typed.hasSuffix("/") ? "" : (path as NSString).lastPathComponent
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: parent) else { return [] }
        return names
            .filter { name in
                (start.hasPrefix(".") || !name.hasPrefix("."))
                    && (start.isEmpty || name.range(of: start, options: [.anchored, .caseInsensitive]) != nil)
            }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .compactMap { name in
                var isFolder: ObjCBool = false
                let full = (parent as NSString).appendingPathComponent(name)
                guard files.fileExists(atPath: full, isDirectory: &isFolder), isFolder.boolValue else { return nil }
                return Location(URL(filePath: full, directoryHint: .isDirectory))
            }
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

extension Split {
    /// The local addresses a terminal's programs printed, newest first.
    var localAddresses: [URL] {
        guard case .terminal(let client) = content else { return [] }
        return client.localAddresses
    }

    /// Where a split is: a terminal's folder, or a page's address with the title it shows there.
    var location: Location? {
        switch content {
        case .page(let page): Location(page.address, title: page.problem == nil ? page.title : nil)
        case .terminal: folder.map { Location($0) }
        }
    }
}

extension Tab {
    /// The local addresses the tab's terminals printed, the focused one's first, each once.
    var localAddresses: [URL] { unique(([focused] + orderedSplits).flatMap(\.localAddresses)) }
}

extension Window {
    /// The local addresses the window's terminals printed, the selected tab's first, each once.
    var localAddresses: [URL] { unique(([selectedTab] + tabs).flatMap(\.localAddresses)) }

    /// Whether a page in the window is on an address's site, as the page a local address names stays while a person
    /// moves around it.
    func isOpen(_ address: URL) -> Bool {
        tabs.contains { tab in tab.splits.values.contains { $0.page.map { Page.isSameSite($0.address, address) } == true } }
    }
}

private func unique(_ urls: [URL]) -> [URL] {
    var seen = Set<URL>()
    return urls.filter { seen.insert($0).inserted }
}

/// The glass list under the location field: a row for each location, and the selected one on the palette's quiet fill.
/// Up and Down move the selection, so the pointer only shows a row's buttons.
struct LocationList: View {
    let rows: [Location]
    let selection: Int?
    let open: (Location) -> Void
    let toggle: (Location) -> Void
    let forget: (Location) -> Void
    @State private var hovered: URL?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.url) { index, row in
                LocationRow(location: row, showsButtons: index == selection || hovered == row.url,
                            toggle: toggle, forget: forget)
                    .selection(index == selection, cornerRadius: 10)
                    .contentShape(Rectangle())
                    .onTapGesture { open(row) }
                    .onHover { hovered = $0 ? row.url : (hovered == row.url ? nil : hovered) }
            }
        }
        .glassList()
    }
}

/// A location in a glass list: its kind's symbol, its text, a page's title, and a star that keeps it as a favorite. The
/// star shows on favorites, and on a row that shows its buttons, where a recent also shows the xmark that forgets it.
struct LocationRow: View {
    let location: Location
    let showsButtons: Bool
    let toggle: (Location) -> Void
    let forget: (Location) -> Void

    var body: some View {
        let workspace = Workspace.shared
        let isFavorite = workspace.isFavorite(location.url)
        HStack(spacing: 8) {
            Image(systemName: Symbol.of(location))
                .frame(width: 16)
                .foregroundStyle(.secondary)
            Text(location.text)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Text(location.isFolder ? "New terminal here" : location.title ?? "")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if showsButtons, !isFavorite, workspace.recents.contains(where: { $0.url == location.url }) {
                ForgetButton { forget(location) }
            }
            Button { toggle(location) } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(isFavorite || showsButtons ? 1 : 0)
            .accessibilityLabel(isFavorite ? "Remove from Favorites" : "Add to Favorites")
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
    }
}

/// The xmark that forgets a recent, on a faint circle under the pointer.
private struct ForgetButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 20)
                .background { if isHovered { Circle().fill(.primary.opacity(0.12)) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { isHovered = $0 }
        .accessibilityLabel("Remove from Recents")
    }
}
