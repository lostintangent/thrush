import Foundation
import Testing
@testable import ThrushCore

@Test func luminanceFollowsWCAGForEveryComponent() {
    for component in 0...255 {
        let value = Double(component) / 255
        let linear = value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        let gray = UInt8(component)
        #expect(Terminal.RGB(red: gray, green: gray, blue: gray).luminance == 0.2126 * linear + 0.7152 * linear + 0.0722 * linear)
    }
}
