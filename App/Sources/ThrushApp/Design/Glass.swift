import AppKit
import SwiftUI
import Thrush

extension View {
    /// Regular glass, or with Reduce Transparency or Increase Contrast the theme's opaque backing with an outline.
    func surface<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        modifier(Surface(shape: shape, interactive: interactive))
    }
}

private struct Surface<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reducesTransparency || contrast == .increased {
            let theme = scheme == .dark ? TerminalTheme.dark : TerminalTheme.light
            content
                .background(shape.fill(scheme == .dark ? Color(red: 0x1D / 255, green: 0x29 / 255, blue: 0x34 / 255)
                                                      : Color(red: 0xE8 / 255, green: 0xEE / 255, blue: 0xF1 / 255)))
                .overlay(shape.stroke(Color(theme.palette.ansi[8]).opacity(0.55), lineWidth: 1))
        } else {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        }
    }
}

/// The system's material behind the window, which lights the canvas with whatever is behind it.
struct WindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
