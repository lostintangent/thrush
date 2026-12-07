#if os(macOS)
import CryptoKit
import Darwin
import Foundation

extension TerminalServer {
    /// What a login gives every app, which the user's login shell builds on, so a shell looks the same whoever
    /// started the server. It keeps only the agent's socket, the text encoding and a language from `process`.
    package static func loginEnvironment(shell: String, from process: [String: String] = ProcessInfo.processInfo.environment)
        -> [String: String] {
        var environment = process.filter { $0.key == "SSH_AUTH_SOCK" || $0.key == "__CF_USER_TEXT_ENCODING" }
        if let user = getpwuid(getuid())?.pointee {
            environment["HOME"] = String(cString: user.pw_dir)
            environment["USER"] = String(cString: user.pw_name)
            environment["LOGNAME"] = String(cString: user.pw_name)
        }
        var temporary = [CChar](repeating: 0, count: Int(PATH_MAX))
        if confstr(_CS_DARWIN_USER_TEMP_DIR, &temporary, temporary.count) > 0 {
            environment["TMPDIR"] = temporary.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        }
        // The login shell adds the rest of the path from /etc/paths.
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["SHELL"] = shell
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["LANG"] = process["LANG"].flatMap { $0.isEmpty ? nil : $0 } ?? language
        return environment
    }

    /// The user's language and region as a UTF-8 locale, as Terminal sets it, when the system has that locale.
    private static var language: String {
        let locale = Locale.current
        if let language = locale.language.languageCode?.identifier, let region = locale.region?.identifier,
           FileManager.default.fileExists(atPath: "/usr/share/locale/\(language)_\(region).UTF-8") {
            return "\(language)_\(region).UTF-8"
        }
        return "en_US.UTF-8"
    }

    /// `environment` with what sets `shell` up to run its script from Shells, the one row per shell here. zsh starts
    /// with `ZDOTDIR` at a folder whose `.zshenv` is its script, which puts back any `ZDOTDIR` that came in, and bash
    /// runs its script as `PROMPT_COMMAND` and shows `PS0` as each command starts. A shell with no row, such as fish,
    /// starts as it is.
    static func settingUp(_ shell: String, in environment: [String: String]) -> [String: String] {
        var environment = environment
        switch URL(filePath: shell).lastPathComponent {
        case "zsh":
            let script = Data(PackageResources.zsh_zsh)
            // Each version of the script has a folder of its own, so servers that carry different ones share none.
            let hash = SHA256.hash(data: script).prefix(8).map { String(format: "%02x", $0) }.joined()
            let folder = FileManager.default.temporaryDirectory.appending(path: "thrush-zsh-" + hash)
            let file = folder.appending(path: ".zshenv")
            // The system clears temporary files, so the server writes the script again when it's gone.
            if (try? Data(contentsOf: file)) != script {
                // A shell whose ZDOTDIR has no .zshenv would skip the user's own, so it starts without one instead.
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    try script.write(to: file, options: .atomic)
                } catch { return environment }
            }
            if let folder = environment["ZDOTDIR"] { environment["THRUSH_ZDOTDIR"] = folder }
            environment["ZDOTDIR"] = folder.path
        case "bash":
            // Without the script's last newline, a command the user's startup files add after it still parses.
            environment["PROMPT_COMMAND"] = String(decoding: PackageResources.bash_bash, as: UTF8.self)
                .trimmingCharacters(in: .newlines)
            // OSC 133 C marks where the command's output starts, written as prompt escapes that bash decodes.
            environment["PS0"] = #"\e]133;C\a"#
        default:
            break
        }
        return environment
    }
}
#endif
