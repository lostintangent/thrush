// Writes the table find folds case with past ASCII, from Unicode's simple case folding: the C and S mappings in
// CaseFolding.txt.
// Run curl -s https://www.unicode.org/Public/17.0.0/ucd/CaseFolding.txt | swift scripts/generate-case-folding.swift > Sources/ThrushCore/Viewport/CaseFolding.swift
//
// A run is scalars one or two apart that fold by the same offset, such as Greek's capitals, or the capitals that
// alternate with their small letters through Latin Extended-A.

var runs: [(first: UInt32, count: UInt32, stride: UInt32, offset: Int32)] = []
var version = ""
while let line = readLine() {
    if line.hasPrefix("# CaseFolding-") { version = String(line.dropFirst(14).dropLast(4)) }
    let fields = line.split(separator: ";").map { $0.split(separator: " ").joined() }
    guard fields.count >= 3, fields[1] == "C" || fields[1] == "S" else { continue }
    let from = UInt32(fields[0], radix: 16)!, offset = Int32(UInt32(fields[2], radix: 16)!) - Int32(from)
    guard from >= 0x80 else { continue }
    if let run = runs.last, run.offset == offset {
        let gap = from - (run.first + (run.count - 1) * run.stride)
        if run.count == 1 ? gap <= 2 : gap == run.stride {
            runs[runs.count - 1] = (run.first, run.count + 1, gap, offset)
            continue
        }
    }
    runs.append((from, 1, 1, offset))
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
    let offset = UInt32(bitPattern: run.offset << 1 ^ run.offset >> 31)
    stream += bytes(of: run.first - previous) + bytes(of: run.count << 1 | (run.stride - 1)) + bytes(of: offset)
    previous = run.first
}

print("""
// Unicode \(version)'s simple case folding past ASCII, which find matches without case by.
// Regenerate with curl -s https://www.unicode.org/Public/\(version)/ucd/CaseFolding.txt | swift scripts/generate-case-folding.swift > Sources/ThrushCore/Viewport/CaseFolding.swift
extension Viewport {
    /// Three numbers for each run of scalars that fold by the same offset: how far its first scalar is past the
    /// first scalar of the run before it, its length shifted left by 1 with 1 when its scalars are two apart, and
    /// its offset shifted left by 1 with every bit flipped when it's negative. Each takes seven bits to a byte,
    /// highest first, with the high bit set when more follow, so the table is under a third the size of its words.
    static let foldRunBytes: [UInt8] = [
""")
for start in stride(from: 0, to: stream.count, by: 16) {
    print("        " + stream[start..<min(start + 16, stream.count)].map(hex).joined(separator: ", ") + ",")
}
print("""
    ]
}
""")
