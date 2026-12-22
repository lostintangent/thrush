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

    /// A native color in sRGB, without its opacity, or nil when it has no RGB form.
    init?(_ color: CGColor) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let srgb = color.converted(to: space, intent: .defaultIntent, options: nil),
              let c = srgb.components, c.count >= 3 else { return nil }
        func byte(_ value: CGFloat) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
        self.init(red: byte(c[0]), green: byte(c[1]), blue: byte(c[2]))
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
