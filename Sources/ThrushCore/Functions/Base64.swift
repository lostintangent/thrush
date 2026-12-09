// Base64 carries binary data in text, as OSC 52's copies and kitty's images do.

enum Base64 {
    /// The bytes that `text` encodes from `start` up to any padding, or nil when it holds a byte base64 doesn't
    /// use. Bits left over after the last whole byte are dropped. It takes the whole array, so slicing it here
    /// lets the compiler check bounds once rather than for every byte, and it's inlined into each caller, which
    /// saves its loop an instruction a byte.
    @inline(__always)
    static func decode(_ text: [UInt8], from start: Int) -> [UInt8]? {
        let encoded = text[start...].prefix { $0 != UInt8(ascii: "=") }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(encoded.count / 4 * 3 + 2)
        var bits: UInt32 = 0
        var count = 0
        for byte in encoded {
            guard let value = value(of: byte) else { return nil }
            bits = bits << 6 | value
            count += 6
            if count >= 8 {
                count -= 8
                bytes.append(UInt8(truncatingIfNeeded: bits >> count))
            }
        }
        return bytes
    }

    /// Appends `bytes` in base64, padded to a multiple of four characters.
    static func encode(_ bytes: ArraySlice<UInt8>, into text: inout [UInt8]) {
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let count = min(3, bytes.endIndex - index)
            var group: UInt32 = 0
            for offset in 0..<3 { group = group << 8 | (offset < count ? UInt32(bytes[index + offset]) : 0) }
            for position in 0..<4 {
                text.append(position <= count ? digits[Int(group >> (18 - 6 * position) & 63)] : UInt8(ascii: "="))
            }
            index += count
        }
    }

    private static let digits = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

    private static func value(of digit: UInt8) -> UInt32? {
        switch digit {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): UInt32(digit - UInt8(ascii: "A"))
        case UInt8(ascii: "a")...UInt8(ascii: "z"): UInt32(digit - UInt8(ascii: "a")) + 26
        case UInt8(ascii: "0")...UInt8(ascii: "9"): UInt32(digit - UInt8(ascii: "0")) + 52
        case UInt8(ascii: "+"): 62
        case UInt8(ascii: "/"): 63
        default: nil
        }
    }
}
