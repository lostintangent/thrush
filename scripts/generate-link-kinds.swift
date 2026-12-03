// Writes the table of what each character past ASCII is to a URL, from the Swift standard library's Unicode data.
// Run swift scripts/generate-link-kinds.swift > Sources/ThrushCore/Viewport/LinkFinder+Kinds.swift
//
// Letters, marks, decimal digits and letter numbers of any script are 0, White_Space is 1, punctuation is 2, and
// everything else assigned is 3. An unassigned scalar takes the kind of the run it sits in.

func kind(_ scalar: Unicode.Scalar) -> UInt32? {
    let properties = scalar.properties
    if properties.isWhitespace { return 1 }
    switch properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark,
         .spacingMark, .enclosingMark, .decimalNumber, .letterNumber:
        return 0
    case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
         .finalPunctuation, .otherPunctuation:
        return 2
    case .unassigned:
        return nil
    default:
        return 3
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

func hex(_ word: UInt32) -> String {
    let digits = String(word, radix: 16, uppercase: true)
    return "0x" + String(repeating: "0", count: max(0, 8 - digits.count)) + digits
}

print("""
// What each character past ASCII is to a URL, from Unicode \(version.major).\(version.minor)'s general categories and White_Space.
// Regenerate with swift scripts/generate-link-kinds.swift > Sources/ThrushCore/Viewport/LinkFinder+Kinds.swift
extension LinkFinder {
    /// Each run of characters of one kind: its first scalar shifted left by 2, with the kind in the low 2 bits.
    static let kindRuns: [UInt32] = [
""")
for start in stride(from: 0, to: runs.count, by: 8) {
    print("        " + runs[start..<min(start + 8, runs.count)].map(hex).joined(separator: ", ") + ",")
}
print("""
    ]
}
""")
