import CoreGraphics
import ThrushCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension Terminal.RGB {
    var vector: SIMD4<Float> {
        SIMD4(Float(red) / 255, Float(green) / 255, Float(blue) / 255, 1)
    }

    var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }
}

#if os(macOS)
extension NSColor {
    convenience init(terminal color: Terminal.RGB) {
        self.init(cgColor: color.cgColor)!
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}
#else
extension UIColor {
    convenience init(terminal color: Terminal.RGB) {
        self.init(cgColor: color.cgColor)
    }
}
#endif

// Colors for native controls beside the canvas. The opaque backing replaces glass under Reduce Transparency.
package extension TerminalTheme {
    var opaqueBacking: Terminal.RGB {
        var theme = self
        theme.backgroundOpacity = 1
        if theme == .dark { return .init(red: 0x1D, green: 0x29, blue: 0x34) }
        if theme == .light { return .init(red: 0xE8, green: 0xEE, blue: 0xF1) }
        return .init(red: 0x2A, green: 0x27, blue: 0x24)
    }
}
