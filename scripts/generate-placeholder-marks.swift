// Writes the table of the combining marks that number a kitty Unicode placeholder's row, column and image id, from
// kitty's rowcolumn-diacritics.txt.
// Run curl -s https://raw.githubusercontent.com/kovidgoyal/kitty/a79dd3996ac55e1c89c8cc916e3a598739761455/gen/rowcolumn-diacritics.txt | swift scripts/generate-placeholder-marks.swift > Sources/ThrushCore/Viewport/Placeholder+Marks.swift

var marks: [UInt32] = []
while let line = readLine() {
    guard !line.hasPrefix("#"), let field = line.split(separator: ";").first, let mark = UInt32(field, radix: 16) else {
        continue
    }
    precondition(mark > marks.last ?? 0, "The marks must rise, so a binary search finds each one's number.")
    marks.append(mark)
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
for mark in marks {
    stream += bytes(of: mark - previous)
    previous = mark
}

print("""
// The \(marks.count) combining marks that number a kitty Unicode placeholder's row, column and image id, from kitty's rowcolumn-diacritics.txt.
// Regenerate with curl -s https://raw.githubusercontent.com/kovidgoyal/kitty/a79dd3996ac55e1c89c8cc916e3a598739761455/gen/rowcolumn-diacritics.txt | swift scripts/generate-placeholder-marks.swift > Sources/ThrushCore/Viewport/Placeholder+Marks.swift
extension Placeholder {
    /// How far each mark is past the one before it, in the file's order. Each takes seven bits to a byte, highest
    /// first, with the high bit set when more follow, so the table is under a third the size of its words.
    static let markBytes: [UInt8] = [
""")
for start in stride(from: 0, to: stream.count, by: 16) {
    print("        " + stream[start..<min(start + 16, stream.count)].map(hex).joined(separator: ", ") + ",")
}
print("""
    ]
}
""")
