import AppKit
import SwiftUI
import Thrush

/// A terminal's size in columns and rows on glass in the middle of its grid, while a divider or the window's edge is
/// dragged. It fades in as the size changes, and out once the size has held for 0.6 s. Opening, closing and zooming a
/// split change its size too, but show nothing.
///
/// Making glass takes longer than a frame of a drag can spare, so the shown tab's badges are made once the app has been
/// quiet for a moment and kept at no opacity, where they cost nothing until they show. A hidden tab's badges go the
/// same way. A badge whose drag begins before it's made is made as it shows.
struct SizeBadge: View {
    let client: TerminalClient
    let tab: Tab
    /// Whether the badge's tab shows.
    let isActive: Bool
    let window: NSWindow?
    @State private var isMade = false
    @State private var isShown = false
    /// The size the badge reads, which holds while it's hidden, so a hidden badge's glass never changes.
    @State private var size: Terminal.Size?
    /// When a drag last changed the size. The program's answer to the drag's last size can land just after it ends.
    @State private var dragged = ContinuousClock.now
    /// How far the strip reaches down over the terminal, which is nothing unless its split is at the window's top.
    @State private var strip: CGFloat = 0

    var body: some View {
        ZStack {
            if isMade {
                Text(verbatim: size.map { "\($0.columns) × \($0.rows)" } ?? "")
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .surface(Capsule())
                    .opacity(isShown ? 1 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, strip)
                    .onGeometryChange(for: CGFloat.self) { [height = StripMotion.height] in
                        max(0, height - $0.frame(in: .global).minY)
                    } action: {
                        strip = $0
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: client.size) { old, new in
            guard old != nil else { return }
            if tab.isResizing || window?.inLiveResize == true {
                dragged = .now
            } else if !isShown {
                return
            } else if dragged.duration(to: .now) > .seconds(0.4) {
                // A shown badge hides as soon as something else, such as zooming, changes the size.
                withAnimation(.easeIn(duration: 0.25)) { isShown = false }
                return
            }
            isMade = true
            if !isShown { withAnimation(.easeOut(duration: 0.1)) { isShown = true } }
            size = new
        }
        // Each change of size restarts the wait, so the badge follows a size that lands just after the drag ends.
        .task(id: client.size) {
            guard (try? await Task.sleep(for: .seconds(0.6))) != nil, isShown else { return }
            withAnimation(.easeIn(duration: 0.25)) { isShown = false }
        }
        .task(id: isActive) {
            await withCheckedContinuation { done in WindowController.whenQuiet(for: 0.3) { done.resume() } }
            guard !Task.isCancelled else { return }
            if isActive {
                if !isMade { size = client.size }
            } else {
                isShown = false
            }
            isMade = isActive
        }
    }
}
