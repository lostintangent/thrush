#if os(macOS)
import Darwin
import Foundation

/// A Mac app's server keeps its address in a file the app names, which only the user can read. The app picks the address
/// the first time it asks for its URL, so it knows where its shells are before the server answers, and a server that
/// starts again listens where its clients left it. The server holds a lock on the file while it runs, which ends with its
/// process however that ends, so the process it records counts only while the lock is held.
extension TerminalServer {
    /// What the file holds, as JSON.
    struct Record: Codable {
        var port: UInt16
        var secret: String
        var process: pid_t?
        /// The path the server's executable ran from, and the inode of the file it ran, which an update replaces.
        var executable: String?
        var inode: UInt64?
    }

    /// Where the app's clients attach to the server that serves from `file`, with its secret.
    ///
    /// The first time, it picks a free port on 127.0.0.1 and a random secret, and writes them to `file`, making its
    /// folder if it's missing.
    public static func url(file: URL) -> URL {
        let record = record(in: file) ?? create(file)
        let url = URL(string: "http://127.0.0.1:\(record.port)/")!
        return url.appending(queryItems: [URLQueryItem(name: "secret", value: record.secret)])
    }

    /// The process of the server that serves from `file`, or nil when none does. Send it SIGTERM to end the server and
    /// its shells.
    public static func process(file: URL) -> pid_t? {
        let descriptor = open(file.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
        guard fcntl(descriptor, F_GETLK, &lock) == 0, lock.l_type != F_UNLCK else { return nil }
        return record(in: file)?.process
    }

    /// Moves the server that serves from `file` onto the build an update put where its executable was, with every shell.
    ///
    /// When the file at the path the server ran from isn't the one it runs, it sends the server SIGHUP and waits up to 2
    /// seconds for the new build to listen, so the app's clients attach to it rather than reconnect. A server whose
    /// executable is still there, such as one another copy of the app runs, carries on as it is, and so does one whose app
    /// moved, which serves its shells until it ends.
    public static func update(file: URL) {
        guard let process = process(file: file), let record = record(in: file), let executable = record.executable,
              let inode = inode(of: executable), inode != record.inode else { return }
        kill(process, SIGHUP)
        let deadline = ContinuousClock.now + .seconds(2)
        while self.record(in: file)?.inode != inode, ContinuousClock.now < deadline { usleep(10_000) }
    }

    /// The record in `file`, or nil when there's none. A server writes it in place, so a read that catches a write
    /// halfway reads again.
    static func record(in file: URL) -> Record? {
        for _ in 0..<10 {
            guard let data = try? Data(contentsOf: file) else { return nil }
            if let record = try? JSONDecoder().decode(Record.self, from: data) { return record }
            usleep(1_000)
        }
        return nil
    }

    /// Opens `file` and takes its lock, or returns nil while another server holds it.
    static func lock(_ file: URL) throws -> Int32? {
        let descriptor = open(file.path, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(errno) }
        // An open file's lock rather than a process's, which would drop as the process closed any descriptor to the file.
        var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
        if fcntl(descriptor, F_OFD_SETLK, &lock) == 0 { return descriptor }
        let error = errno
        close(descriptor)
        if error == EAGAIN { return nil }
        throw POSIXError(error)
    }

    /// Writes `record` over the file `descriptor` has open, in place, so the lock stays on the file at the path.
    static func write(_ record: Record, to descriptor: Int32) throws {
        let data = try JSONEncoder().encode(record)
        let written = data.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, 0) }
        guard written == data.count, ftruncate(descriptor, off_t(data.count)) == 0 else { throw POSIXError(errno) }
    }

    static func inode(of path: String) -> UInt64? {
        var info = stat()
        return stat(path, &info) == 0 ? UInt64(info.st_ino) : nil
    }

    /// Makes `file` with a free port and a random secret, unless another process makes it first, whose record it reads.
    static func create(_ file: URL) -> Record {
        let record = Record(port: freePort(), secret: UUID().uuidString)
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appending(path: ".\(file.lastPathComponent)-\(UUID().uuidString)").path
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return record }
        defer { unlink(temporary) }
        let written = (try? write(record, to: descriptor)) != nil
        close(descriptor)
        // Linking fails when the file exists, so the app and a server that make it at once read the same one.
        guard written, link(temporary, file.path) != 0 else { return record }
        if let theirs = self.record(in: file) { return theirs }
        // A file that never reads whole is replaced.
        rename(temporary, file.path)
        return record
    }

    /// A port that nothing on this Mac holds, which the system picks. It asks for any address, because a connection
    /// another app holds from the same port on another address still keeps the server from listening on 127.0.0.1.
    package static func freePort() -> UInt16 {
        let probe = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(probe) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_ANY
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                _ = bind(probe, address, length)
                _ = getsockname(probe, address, &length)
            }
        }
        return UInt16(bigEndian: address.sin_port)
    }
}

private extension POSIXError {
    init(_ number: Int32) { self.init(POSIXErrorCode(rawValue: number) ?? .EIO) }
}
#endif
