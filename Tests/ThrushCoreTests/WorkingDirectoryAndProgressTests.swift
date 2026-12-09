import Testing
import ThrushCore

private let esc = "\u{1b}"

private func write(_ text: String, to terminal: inout Terminal) {
    #expect(terminal.write(Array(text.utf8)).isEmpty)
}

@Test func theWorkingDirectoryIsTheURLTheShellSentAtEverySplit() {
    // fish 4.2.1 starting in /private/tmp/capture, then after `cd 'a b/ü'`, with its host name replaced.
    let start = "\(esc)]7;file://mac/private/tmp/capture\u{07}\(esc)]0;/p/t/capture\u{07}$ "
    let cd = "\(esc)]7;file://mac/tmp/capture/a%20b/%C3%BC\u{07}\(esc)]0;~/a/ü\u{07}$ "
    let bytes = Array((start + cd).utf8)
    for split in 0...bytes.count {
        var terminal = Terminal(size: .init(columns: 20, rows: 2))
        #expect(terminal.write(bytes.prefix(split)).isEmpty)
        #expect(terminal.write(bytes.dropFirst(split)).isEmpty)
        #expect(terminal.workingDirectory == "file://mac/tmp/capture/a%20b/%C3%BC", "byte split \(split)")
        #expect(terminal.title == "~/a/ü")
    }

    var terminal = Terminal(size: .init(columns: 20, rows: 2))
    write(start, to: &terminal)
    #expect(terminal.workingDirectory == "file://mac/private/tmp/capture")
    // An empty report, with or without its semicolon, says the shell doesn't know.
    write("\(esc)]7;\(esc)\\", to: &terminal)
    #expect(terminal.workingDirectory.isEmpty)
    write(cd + "\(esc)]7\u{07}", to: &terminal)
    #expect(terminal.workingDirectory.isEmpty)
}

@Test func cargoReportsABuildsProgress() {
    // What cargo 1.98.1 sent around its progress bar while it built seven crates, and then while a build of them
    // failed, with `CARGO_TERM_PROGRESS_TERM_INTEGRATION=true`.
    let build = ["0;", "0;", "0;", "1;0", "1;14", "1;28", "1;42", "1;57", "1;71", "1;85", "0;", "0;"]
    let failedBuild = ["0;", "0;", "0;", "1;0", "1;0", "1;0", "2;14", "2;28", "2;42", "2;71", "2;100", "2;100"]
    for (reports, ends) in [(build, nil), (failedBuild, TerminalProgress(state: .error, percent: 100))] {
        var terminal = Terminal(size: .init(columns: 80, rows: 4))
        for report in reports {
            write("\(esc)[1m\(esc)[96m    Building\(esc)[0m [===>   ] 1/7: c1  \(esc)]9;4;\(report)\(esc)\\\r", to: &terminal)
            let percent = report.split(separator: ";").last.flatMap { Int($0) }
            let expected: TerminalProgress? = switch report.first {
            case "1": TerminalProgress(state: .normal, percent: percent!)
            case "2": TerminalProgress(state: .error, percent: percent!)
            default: nil
            }
            #expect(terminal.progress == expected, "\(report)")
        }
        #expect(terminal.progress == ends)
        #expect(terminal.text(inRow: 0).hasPrefix("    Building [===>   ] 1/7: c1"))
    }
}

@Test func progressReadsWhatAProgramLeavesOutAndIgnoresWhatIsntProgress() {
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    func report(_ payload: String) -> TerminalProgress? {
        write("\(esc)]9;\(payload)\u{07}", to: &terminal)
        return terminal.progress
    }
    #expect(report("4;1") == .init(state: .normal, percent: 0))
    #expect(report("4;1;40") == .init(state: .normal, percent: 40))
    // An error or a pause without a percent stays where the task was, and a percent past 100 is 100.
    #expect(report("4;2") == .init(state: .error, percent: 40))
    #expect(report("4;4;") == .init(state: .paused, percent: 40))
    #expect(report("4;4;0") == .init(state: .paused, percent: 0))
    #expect(report("4;1;250") == .init(state: .normal, percent: 100))
    #expect(report("4;3;60") == .init(state: .indeterminate, percent: 0))
    #expect(report("4;2") == .init(state: .error, percent: 0))
    #expect(report("4;1;55") == .init(state: .normal, percent: 55))

    // An iTerm2 notification, a state or percent that isn't one and a field too many change nothing.
    for payload in ["Build finished", "4", "4;", "4;5;10", "4;12", "4;1;5a", "4;1;-5", "4;1;10;", "", "4;0;0;0"] {
        #expect(report(payload) == .init(state: .normal, percent: 55), "\(payload)")
    }
    #expect(report("4;0;100") == nil)
    #expect(terminal.text(inRow: 0).isEmpty)
}

/// DA2 answers as xterm does, so XTVERSION is how a program such as toy learns it can post notifications here.
@Test func xtversionNamesThrush() {
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    func reply(_ text: String) -> String { String(decoding: terminal.write(Array(text.utf8)), as: UTF8.self) }
    #expect(reply("\(esc)[>q\(esc)[>0q") == "\(esc)P>|Thrush\(esc)\\\(esc)P>|Thrush\(esc)\\")
    #expect(reply("\(esc)[>1q").isEmpty)
}

@Test func aResetKeepsTheWorkingDirectoryButEndsTheProgressAndANewShellStartsWithout() {
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    write("\(esc)]7;file://mac/Users/me\u{07}\(esc)]9;4;3\u{07}\(esc)c", to: &terminal)
    #expect(terminal.workingDirectory == "file://mac/Users/me")
    #expect(terminal.progress == nil)
    write("\(esc)]9;4;1;40\u{07}", to: &terminal)
    terminal.startNewShell(at: terminal.size)
    #expect(terminal.workingDirectory.isEmpty && terminal.progress == nil)
}
