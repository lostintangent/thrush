#if os(macOS)
import Darwin
import Dispatch
import Foundation
import ThrushCore

// All PTY events and ownership changes run on the server's serial queue.
final class PseudoTerminal: @unchecked Sendable {
    let fd: Int32
    /// The shell's supervisor, whose child is the shell.
    let supervisor: pid_t
    /// The PTY's device, whose jobs end with the shell.
    let device: dev_t
    private let queue: DispatchQueue
    private let fdSources = DispatchGroup()
    private let reader: DispatchSourceRead
    private let process: DispatchSourceProcess
    private var writer: DispatchSourceWrite?
    /// Input the PTY hasn't taken yet.
    private(set) var input = Data()
    private var closed = false
    private var eof = false
    private var buffer = [UInt8](repeating: 0, count: 32_768)
    /// The foreground process last named, by its ID, start and executable, and the name it goes by.
    private var named: (process: pid_t, started: UInt64, executable: String, program: String)?
    var onOutput: (Data) -> Void = { _ in }
    var onExit: () -> Void = {}
    /// The argument that tells this executable to supervise a shell.
    static let flag = "--pty-child"

    /// Starts `shell` under `name`, its first argument, in `directory` with exactly `environment`.
    convenience init(shell: String, name: String, directory: URL, environment: [String: String], size: Terminal.Size,
                     queue: DispatchQueue, cleanup: DispatchGroup) throws {
        let (child, master, device) = try Self.spawn(shell: shell, name: name, directory: directory,
                                                     environment: environment,
                                                     size: Self.size(columns: size.columns, rows: size.rows))
        self.init(master: master, supervisor: child, device: device, queue: queue, cleanup: cleanup)
    }

    /// Takes the PTY `master`, whose shell runs under `supervisor`, a child of this process.
    ///
    /// A supervisor that already ended is still a child that no one has waited for, so the exit source fires at once.
    init(master: Int32, supervisor child: pid_t, device: dev_t, queue: DispatchQueue, cleanup: DispatchGroup) {
        fd = master
        supervisor = child
        self.device = device
        self.queue = queue
        reader = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        process = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: queue)
        reader.setEventHandler { [weak self] in _ = self?.read() }
        cleanup.enter()
        fdSources.enter()
        reader.setCancelHandler { [fdSources] in fdSources.leave() }
        fdSources.notify(queue: .global()) {
            Self.endJobs(on: device, of: child)
            close(master) // An exiting child may itself be waiting for the PTY to close.
            kill(-child, SIGKILL)
            kill(child, SIGKILL)
            while waitpid(child, nil, 0) == -1 && errno == EINTR {}
            cleanup.leave()
        }
        process.setEventHandler { [weak self] in
            guard let self, !closed else { return }
            // Child exit can be delivered before the final PTY readability notification.
            while read() > 0 {}
            onExit()
        }
        reader.activate()
        process.activate()
    }

    private func read() -> Int {
        guard !closed else { return 0 }
        var count: Int
        repeat { count = Darwin.read(fd, &buffer, buffer.count) } while count == -1 && errno == EINTR
        if count > 0 { onOutput(Data(buffer.prefix(count))); return count }
        if !eof && (count == 0 || (count == -1 && errno == EIO)) { eof = true; reader.suspend() }
        return 0
    }

    /// The name of the program in the shell's foreground, such as `vim`, or nil while the shell waits at its prompt.
    func program() -> String? {
        guard !closed else { return nil }
        var leader = tcgetpgrp(fd)
        guard leader > 0, leader != supervisor else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(leader, PROC_PIDTBSDINFO, 0, &info, size) != size {
            // A pipeline's first program can end before the rest, as `cat file | less` leaves it.
            let width = MemoryLayout<pid_t>.size
            var members = [pid_t](repeating: 0, count: 8)
            let bytes = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(leader), &members, Int32(members.count * width))
            guard bytes >= width, proc_pidinfo(members[0], PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            leader = members[0]
        }
        // While the shell waits at its prompt, it leads the foreground group itself.
        guard info.pbi_ppid != UInt32(supervisor) else { return nil }
        let name = Self.text(info.pbi_name)
        let executable = name.isEmpty ? Self.text(info.pbi_comm) : name
        // A process the shell forked is still the shell until it runs a program. It isn't remembered, because the
        // program can be that same shell under the same ID and start, as a `#!/bin/sh` script runs bash on a Mac.
        guard info.pbi_flags & UInt32(PROC_FLAG_EXEC) != 0 else { return executable }
        let started = info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
        // A process's script is read once, and again only when it runs another executable in its place.
        if let named, named.process == leader, named.started == started, named.executable == executable {
            return named.program
        }
        let program = Self.script(of: leader) ?? executable
        named = (leader, started, executable, program)
        return program
    }

    /// The name of the script the program `pid` runs, or nil when it runs none. It runs one when its first argument that
    /// isn't an option is a file whose `#!` line names the program, as `copilot`'s `#!/usr/bin/env node` names node.
    /// So `vim deploy.sh` only reads a script, and reports vim.
    private static func script(of pid: pid_t) -> String? {
        var request = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&request, 3, nil, &size, nil, 0) == 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&request, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return nil }
        // The argument count, then the executable's path, zeros up to the arguments, and each argument ending in a zero.
        let count = Int(bytes.withUnsafeBytes { $0.load(as: Int32.self) })
        let arguments = bytes[4..<size].drop { $0 != 0 }.drop { $0 == 0 }
            .split(separator: 0, maxSplits: count, omittingEmptySubsequences: false).prefix(count)
            .map { String(decoding: $0, as: UTF8.self) }
        guard let program = arguments.first, let path = arguments.dropFirst().first(where: { !$0.hasPrefix("-") })
        else { return nil }
        var folder = proc_vnodepathinfo()
        let width = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        if !path.hasPrefix("/") && proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &folder, width) != width { return nil }
        let file = path.hasPrefix("/") ? path : text(folder.pvi_cdir.vip_path) + "/" + path
        // Only a regular file opens, so a pipe or a device the program reads never blocks or loses what it holds.
        var status = stat()
        guard stat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { return nil }
        let descriptor = open(file, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var line = [UInt8](repeating: 0, count: 512)
        let read = Darwin.read(descriptor, &line, line.count)
        guard read > 2, line[0] == UInt8(ascii: "#"), line[1] == UInt8(ascii: "!") else { return nil }
        func name(_ path: String) -> Substring { path.split(separator: "/").last ?? "" }
        let words = line[2..<read].prefix { $0 != UInt8(ascii: "\n") }
            .split { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }
        guard words.contains(where: { name(String(decoding: $0, as: UTF8.self)) == name(program) }) else { return nil }
        return String(name(path))
    }

    private static func text<Field>(_ field: Field) -> String {
        withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    func resize(columns: Int, rows: Int) {
        var size = Self.size(columns: columns, rows: rows)
        _ = ioctl(fd, TIOCSWINSZ, &size)
    }

    func write(_ data: Data) -> Bool {
        guard !closed, input.count + data.count <= 1_048_576 else { return false }
        input.append(data)
        flush()
        return true
    }

    private func flush() {
        guard !closed else { return }
        while !input.isEmpty {
            let n = input.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n > 0 { input.removeFirst(n); continue }
            if n == -1 && errno == EINTR { continue }
            if n == -1 && errno == EAGAIN && writer == nil {
                let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
                fdSources.enter()
                source.setCancelHandler { [fdSources] in fdSources.leave() }
                source.setEventHandler { [weak self] in self?.flush() }
                writer = source
                source.activate()
            }
            return
        }
        writer?.cancel()
        writer = nil
    }

    func stop() {
        guard !closed else { return }
        closed = true
        writer?.cancel()
        process.cancel()
        if eof { reader.resume() }
        reader.cancel()
    }

    private static func size(columns: Int, rows: Int) -> winsize {
        winsize(ws_row: UInt16(rows), ws_col: UInt16(columns), ws_xpixel: 0, ws_ypixel: 0)
    }

    /// Starts this executable as the shell's supervisor, leading a new session with the PTY as its standard streams.
    private static func spawn(shell: String, name: String, directory: URL, environment: [String: String],
                              size: winsize) throws -> (child: pid_t, master: Int32, device: dev_t) {
        guard let executable = Bundle.main.executablePath else { throw POSIXError(.ENOENT) }
        var master: Int32 = -1, slave: Int32 = -1, size = size, tty = stat()
        var path = [CChar](repeating: 0, count: 128)
        try check(openpty(&master, &slave, &path, nil, &size) == 0 ? 0 : errno)
        defer { close(slave) }
        do {
            try check(fstat(slave, &tty) == 0 && fcntl(master, F_SETFL, O_NONBLOCK) == 0 ? 0 : errno)
            var files: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
            try check(posix_spawn_file_actions_init(&files))
            defer { posix_spawn_file_actions_destroy(&files) }
            try check(posix_spawnattr_init(&attributes))
            defer { posix_spawnattr_destroy(&attributes) }
            var all = sigset_t(), none = sigset_t()
            sigfillset(&all)
            sigemptyset(&none)
            try check(posix_spawnattr_setsigdefault(&attributes, &all))
            try check(posix_spawnattr_setsigmask(&attributes, &none))
            let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
            try check(posix_spawnattr_setflags(&attributes, Int16(flags)))
            try check(posix_spawn_file_actions_addchdir(&files, directory.path))
            // Opening the slave in the new session gives interactive shells a controlling terminal.
            try check(posix_spawn_file_actions_addopen(&files, 0, path, O_RDWR, 0))
            try check(posix_spawn_file_actions_adddup2(&files, 0, 1))
            try check(posix_spawn_file_actions_adddup2(&files, 0, 2))
            let arguments = [executable, flag, shell, name].map { strdup($0) } + [nil]
            // chdir alone leaves the shell to read the folder's real path, through any link in it. PWD gives it the
            // path as named, which a shell keeps only when it names the folder the shell starts in.
            var environment = environment, folder = directory.path(percentEncoded: false)
            if folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
            environment["PWD"] = folder
            let entries = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
            defer { (arguments + entries).forEach { free($0) } }
            var child: pid_t = 0
            try check(posix_spawn(&child, executable, &files, &attributes, arguments, entries))
            return (child, master, tty.st_rdev)
        } catch {
            close(master)
            throw error
        }
    }

    /// Runs as the PTY's session leader until the shell exits, then ends the shell's background jobs.
    ///
    /// It exits normally however the shell ended. Ending by the shell's own signal would make macOS report the app as
    /// crashed whenever a shell crashed.
    static func supervise(shell: String, name: String) -> Int32 {
        let leader = getpid()
        var tty = stat(), child: pid_t = 0
        guard shell.hasPrefix("/"), getsid(0) == leader, isatty(0) == 1, fstat(0, &tty) == 0,
              tcgetsid(0) == leader || ioctl(0, TIOCSCTTY, 0) == 0 else { return 126 }
        let arguments = [strdup(name), nil]
        defer { free(arguments[0]) }
        guard posix_spawn(&child, shell, nil, nil, arguments, environ) == 0 else { return 127 }
        // The child inherits normal dispositions. Only it should react to interactive signals.
        for interactive in [SIGINT, SIGQUIT, SIGTSTP, SIGHUP] { signal(interactive, SIG_IGN) }
        while waitpid(child, nil, 0) == -1 && errno == EINTR {}
        endJobs(on: tty.st_rdev, of: leader)
        return 0
    }

    // Darwin clears a shell's controlling tty when its session leader exits. The supervisor
    // retains that session until it has also ended the shell's background jobs.
    private static func endJobs(on device: dev_t, of leader: pid_t) {
        let type = UInt32(PROC_TTY_ONLY), tty = UInt32(bitPattern: device), width = MemoryLayout<pid_t>.size
        var jobs = [pid_t](repeating: 0, count: max(0, Int(proc_listpids(type, tty, nil, 0))) / width + 32)
        let bytes = proc_listpids(type, tty, &jobs, Int32(jobs.count * width))
        for job in jobs.prefix(max(0, Int(bytes)) / width) where job > 1 && job != leader && getsid(job) == leader {
            kill(job, SIGKILL)
        }
    }

    private static func check(_ error: Int32) throws {
        if error != 0 { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
    }
}
#endif
