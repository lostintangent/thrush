import SwiftUI
import Thrush
import WebKit

/// A window's tab strip over its tabs' splits. Every tab stays in the hierarchy, so a hidden tab's terminals stay
/// current, and only the selected one shows and takes clicks.
struct WindowContent: View {
    let window: Window
    let controller: WindowController

    var body: some View {
        let tab = window.selectedTab
        ZStack {
            ForEach(window.tabs) { tab in
                let isSelected = tab.id == window.selection
                SplitsView(window: window, tab: tab, isActive: isSelected, controller: controller)
                    .opacity(isSelected ? 1 : 0)
                    .allowsHitTesting(isSelected)
                    .accessibilityHidden(!isSelected)
                    .zIndex(isSelected ? 1 : 0)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { TabStrip(window: window) }
        .navigationTitle(tab.title)
        .toolbar {
            if case .page(let page) = tab.focused.content { PageToolbar(page: page) }
        }
        .onChange(of: FocusTarget(tab: tab.id, split: tab.focus), initial: true) { _, target in
            controller.focus(target.split)
        }
    }

    private struct FocusTarget: Equatable {
        let tab: UUID
        let split: UUID
    }
}

/// The window's tabs, each with its title and a close button, and a button for a new tab.
struct TabStrip: View {
    let window: Window

    var body: some View {
        HStack(spacing: 4) {
            ForEach(window.tabs) { tab in
                TabButton(window: window, tab: tab)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            Button {
                withAnimation(.snappy) { Workspace.shared.newTab(in: window) }
            } label: {
                Image(systemName: "plus").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("New Tab")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct TabButton: View {
    let window: Window
    let tab: Tab
    @State private var isHovered = false

    var body: some View {
        let isSelected = window.selection == tab.id
        HStack(spacing: 4) {
            Button {
                withAnimation(.snappy) { Workspace.shared.close(tab, in: window) }
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .opacity(isHovered && window.tabs.count > 1 ? 1 : 0)
            .help("Close Tab")
            Text(tab.title)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
            Color.clear.frame(width: 16, height: 16)
        }
        .font(.system(size: 12))
        .foregroundStyle(isSelected ? .primary : .secondary)
        .padding(.horizontal, 4)
        .frame(maxWidth: 240, minHeight: 24)
        .background(isSelected ? AnyShapeStyle(.selection.opacity(0.35)) : AnyShapeStyle(.clear),
                    in: .rect(cornerRadius: 6))
        .contentShape(.rect(cornerRadius: 6))
        .onTapGesture { window.selection = tab.id }
        .onHover { isHovered = $0 }
    }
}

/// Back, forward, reload and the address of the page in the focused split.
struct PageToolbar: ToolbarContent {
    let page: WebPage
    @State private var address = ""

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Back", systemImage: "chevron.backward") { PageToolbar.goBack(page) }
                .disabled(page.backForwardList.backList.isEmpty)
            Button("Forward", systemImage: "chevron.forward") { PageToolbar.goForward(page) }
                .disabled(page.backForwardList.forwardList.isEmpty)
        }
        ToolbarItem(placement: .principal) {
            TextField("Address", text: $address)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 240, idealWidth: 420)
                .onSubmit { if let url = PageToolbar.url(from: address) { page.load(url) } }
                .onChange(of: page.url, initial: true) { address = page.url?.absoluteString ?? "" }
        }
        ToolbarItem {
            Button("Reload", systemImage: "arrow.clockwise") { page.reload() }
        }
    }

    static func goBack(_ page: WebPage) {
        if let item = page.backForwardList.backList.last { page.load(item) }
    }

    static func goForward(_ page: WebPage) {
        if let item = page.backForwardList.forwardList.first { page.load(item) }
    }

    /// The page an address names, reading one without a scheme as http for a local server and https for the rest.
    static func url(from address: String) -> URL? {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            return url
        }
        guard let url = URL(string: "http://" + trimmed) else { return nil }
        return Workspace.isLocal(url) ? url : URL(string: "https://" + trimmed)
    }
}
