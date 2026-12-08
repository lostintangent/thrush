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
            let theme = Gallery.shared.inUse
            content
                .background(shape.fill(Color(theme.backing(scheme))))
                .overlay(shape.stroke(Color(theme.original(scheme).palette.ansi[8]).opacity(0.55), lineWidth: 1))
        } else {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        }
    }
}

extension View {
    /// A glass list under the strip, as the location field's, New Tab's and Settings are, as wide as the field unless
    /// it says otherwise.
    func glassList(width: CGFloat = StripMotion.fieldWidth) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return font(.system(size: 13))
            .padding(6)
            .frame(width: width)
            .surface(shape)
            // Glass this small barely blurs, so a terminal's text would read through it. A material under the glass
            // frosts it as the palette's larger panel is frosted.
            .background(.regularMaterial, in: shape)
            // A soft shadow, as the palette's, lifts the list off the terminal beneath it.
            .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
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

extension TerminalTheme {
    /// How opaque a terminal's background draws over the window's material in the split that takes keys, and in the
    /// others, which step back nearer the opaque theme.
    static let focusedOpacity = 0.7, unfocusedOpacity = 0.86

    /// The theme with every ink glass would cost contrast moved just far enough to keep it. Over the worst canvas, the
    /// background at 70% over the far end of the material's band, an ink keeps 4.5:1, or all the contrast it has on
    /// the opaque background where that's less. One that falls short moves toward white on a dark background and
    /// toward black on a light one. A weaker ink keeps its own contrast because the move lifts some just short of 4.5:1
    /// past it on the opaque background, such as Solarized's light text, so they keep their hue instead of the black
    /// or white the core gives text under 4.5:1. A box's lines, which the core never recolors, keep their contrast too.
    func deepenedForGlass() -> TerminalTheme {
        let background = palette.background, dark = background.isDark
        let far: [Double] = dark ? [0x4E, 0x4E, 0x4E] : [0xC6, 0xC4, 0xC4]
        let canvas = relativeLuminance(zip(background.levels, far).map { 0.7 * $0 + 0.3 * $1 })
        func deepened(_ ink: Terminal.RGB) -> Terminal.RGB {
            let target = min(4.5, contrast(ink.luminance, background.luminance))
            guard contrast(ink.luminance, canvas) < target else { return ink }
            // In linear light, mixing toward white or black moves the luminance by the same factor as each
            // component, so the luminance that meets the target gives the mix directly.
            let channels = ink.levels.map { linear($0 / 255) }
            let moved: [Double]
            if dark {
                let keep = (1 - (target * (canvas + 0.05) - 0.05)) / (1 - ink.luminance)
                moved = channels.map { 1 - keep * (1 - $0) }
            } else {
                let keep = ((canvas + 0.05) / target - 0.05) / ink.luminance
                moved = channels.map { keep * $0 }
            }
            // The nearest color, or where rounding leaves it short, the next one along the move.
            let levels = moved.map { encoded(min(max($0, 0), 1)) * 255 }
            let nearest = Terminal.RGB(levels.map { $0.rounded() })
            if contrast(nearest.luminance, canvas) >= target { return nearest }
            return Terminal.RGB(levels.map { dark ? $0.rounded(.up) : $0.rounded(.down) })
        }
        var theme = self
        theme.palette = .init(foreground: deepened(palette.foreground), background: background,
                              ansi: palette.ansi.map(deepened))
        return theme
    }
}

private extension Terminal.RGB {
    init(_ levels: [Double]) { self.init(red: UInt8(levels[0]), green: UInt8(levels[1]), blue: UInt8(levels[2])) }

    /// The components, from 0 to 255.
    var levels: [Double] { [Double(red), Double(green), Double(blue)] }

    var luminance: Double { relativeLuminance(levels) }

    /// Whether white text contrasts more than black on this color.
    var isDark: Bool { contrast(1, luminance) > contrast(0, luminance) }
}

/// WCAG's relative luminance of an sRGB color with components from 0 to 255.
private func relativeLuminance(_ levels: [Double]) -> Double {
    zip([0.2126, 0.7152, 0.0722], levels).reduce(0) { $0 + $1.0 * linear($1.1 / 255) }
}

/// WCAG's contrast ratio between two luminances.
private func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

private func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }

private func encoded(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }

extension View {
    /// Marks a list's selected row with a quiet fill of the label color, which keeps the row's text and icon as they
    /// are, so a tint or a mark on it still reads. With Increase Contrast the fill is deeper and outlined, so the
    /// selection never rests on a faint fill alone.
    func selection(_ isSelected: Bool, cornerRadius: CGFloat) -> some View {
        modifier(Selection(isSelected: isSelected, cornerRadius: cornerRadius))
    }
}

private struct Selection: ViewModifier {
    let isSelected: Bool
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.background {
            if isSelected {
                let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                if contrast == .increased {
                    shape.fill(Color.primary.opacity(0.2)).overlay(shape.strokeBorder(Color.primary.opacity(0.6)))
                } else {
                    shape.fill(Color.primary.opacity(scheme == .dark ? 0.14 : 0.10))
                }
            }
        }
    }
}
