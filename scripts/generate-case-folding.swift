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

func hex(_ word: UInt32) -> String {
    let digits = String(word, radix: 16, uppercase: true)
    return "0x" + String(repeating: "0", count: max(0, 8 - digits.count)) + digits
}

var words: [UInt32] = []
for run in runs {
    precondition(run.count < 128 && run.first < 1 << 21)
    words += [run.first << 8 | run.count << 1 | (run.stride - 1), UInt32(bitPattern: run.offset)]
}

print("""
// Unicode \(version)'s simple case folding past ASCII, which find matches without case by.
// Regenerate with curl -s https://www.unicode.org/Public/\(version)/ucd/CaseFolding.txt | swift scripts/generate-case-folding.swift > Sources/ThrushCore/Viewport/CaseFolding.swift
extension Viewport {
    /// Two words for each run of scalars that fold by the same offset: the run's first scalar shifted left by 8, with
    /// its length shifted left by 1 and 1 when its scalars are two apart, then the offset.
    static let foldRuns: [UInt32] = [
""")
for start in stride(from: 0, to: words.count, by: 8) {
    print("        " + words[start..<min(start + 8, words.count)].map(hex).joined(separator: ", ") + ",")
}
print("""
    ]
}
""")
