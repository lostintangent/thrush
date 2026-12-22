import Dispatch
import Foundation
import ThrushFixtures

/// Runs the cases harness.mjs writes through ThrushCore, from the repository's root.
///
///   ConformanceRunner lists      writes the lists of cases where ThrushCore differs from the reference
///   ConformanceRunner replays    prints ThrushCore's replays of every case, a line of JSON each, for replays.mjs
@main
enum ConformanceRunner {
    static let tests = URL(fileURLWithPath: "Tests/ThrushConformanceTests")

    static func main() throws {
        func cases(_ corpus: String) throws -> [ConformanceCase] {
            try ConformanceCase.load(contentsOf: tests.appendingPathComponent("Cases/\(corpus).json"))
        }
        let functions = try cases("functions"), mixed = try cases("programs") + cases("streams")
        switch CommandLine.arguments.dropFirst() {
        case ["lists"]: try writeLists(of: functions + mixed)
        case ["replays"]:
            // A function's cases set one thing at a time, so the reference is probed there. Programs and streams mix
            // them, and the probe then shows what the reference leaves on blank cells and restores with DECRC.
            printReplays(of: mixed, withProbe: false)
            printReplays(of: functions, withProbe: true)
        default:
            FileHandle.standardError.write(Data("Usage: ConformanceRunner lists|replays\n".utf8))
            exit(64)
        }
    }

    /// Lists each case that differs, as a reference defect when a person has given its reason there, and otherwise
    /// as a gap in the function it exercises. A gap keeps its reason too, and a case that matches leaves its list.
    static func writeLists(of cases: [ConformanceCase]) throws {
        let gapsURL = tests.appendingPathComponent("KnownGaps.json"), defectsURL = tests.appendingPathComponent("ReferenceDefects.json")
        let listedGaps = try JSONDecoder().decode([String: KnownGap].self, from: Data(contentsOf: gapsURL))
        let listedDefects = try JSONDecoder().decode([String: ReferenceDefect].self, from: Data(contentsOf: defectsURL))
        var gaps: [String: KnownGap] = [:], defects: [String: ReferenceDefect] = [:]
        for testCase in cases {
            let differences = testCase.differences(in: testCase.run())
            if differences.isEmpty { continue }
            if let reason = listedDefects[testCase.name]?.reason {
                defects[testCase.name] = ReferenceDefect(reason: reason, differences: differences)
            } else {
                gaps[testCase.subject, default: KnownGap(reason: listedGaps[testCase.subject]?.reason, cases: [])].cases.append(testCase.name)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try (encoder.encode(gaps) + Data("\n".utf8)).write(to: gapsURL)
        try (encoder.encode(defects) + Data("\n".utf8)).write(to: defectsURL)
    }

    static func printReplays(of cases: [ConformanceCase], withProbe: Bool) {
        let output = NSLock()
        DispatchQueue.concurrentPerform(iterations: cases.count) { index in
            let encoder = JSONEncoder()
            let lines = cases[index].replays(withProbe: withProbe).reduce(into: Data()) { $0 += try! encoder.encode($1) + Data("\n".utf8) }
            output.withLock { FileHandle.standardOutput.write(lines) }
        }
    }
}
