// Writes the table of what each character past ASCII is to a URL, from the Swift standard library's Unicode data.
// Run swift scripts/generate-link-kinds.swift > Sources/ThrushCore/Viewport/LinkFinder+Kinds.swift
//
// Letters, marks, decimal digits and letter numbers of any script are 0, White_Space and punctuation are 1, and
// everything else assigned is 2. An unassigned scalar takes the kind of the run it sits in.

func kind(_ scalar: Unicode.Scalar) -> UInt32? {
    let properties = scalar.properties
    if properties.isWhitespace { return 1 }
    switch properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark,
         .spacingMark, .enclosingMark, .decimalNumber, .letterNumber:
        return 0
    case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
         .finalPunctuation, .otherPunctuation:
        return 1
    case .unassigned:
        return nil
    default:
        return 2
    }
}

var runs: [UInt32] = []
var version = (major: 0, minor: 0)
for value in UInt32(0x80)...0x10FFFF {
    guard let scalar = Unicode.Scalar(value) else { continue }
    if let age = scalar.properties.age, (age.major, age.minor) > version { version = age }
    guard let kind = kind(scalar), runs.last.map({ $0 & 3 }) != kind else { continue }
    runs.append(value << 2 | kind)
}

func hex(_ byte: UInt8) -> String {
    let digits = String(byte, radix: 16, uppercase: true)
    return "0x" + String(repeating: "0", count: 2 - digits.count) + digits
}

// Seven bits to a byte, highest first, with the high bit set when more follow.
func bytes(of number: UInt32, last: Bool = true) -> [UInt8] {
    let byte = UInt8(number & 127) | (last ? 0 : 128)
    return number < 128 ? [byte] : bytes(of: number >> 7, last: false) + [byte]
}

var stream: [UInt8] = [], previous: UInt32 = 0
for run in runs {
    stream += bytes(of: (run >> 2 - previous) << 2 | run & 3)
    previous = run >> 2
}

print("""
// What each character past ASCII is to a URL, from Unicode \(version.major).\(version.minor)'s general categories and White_Space.
// Regenerate with swift scripts/generate-link-kinds.swift > Sources/ThrushCore/Viewport/LinkFinder+Kinds.swift
extension LinkFinder {
    /// Each run of characters of one kind, as how far its first scalar is past the first scalar of the run before it,
    /// shifted left by 2 with the kind in the low 2 bits. Each number takes seven bits to a byte, highest first, with
    /// the high bit set when more follow, so the table is a third the size of its words.
    static let kindRunBytes: [UInt8] = [
""")
for start in stride(from: 0, to: stream.count, by: 16) {
    print("        " + stream[start..<min(start + 16, stream.count)].map(hex).joined(separator: ", ") + ",")
}
print("""
    ]
}
""")
