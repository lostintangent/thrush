#if os(macOS)
import Darwin
import Foundation

extension TerminalHost {
    /// What a login gives every app, which the user's login shell builds on, so a shell looks the same whoever
    /// started the host.
    static func loginEnvironment(shell: String) -> [String: String] {
        let process = ProcessInfo.processInfo.environment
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
        environment["LANG"] = process["LANG"] ?? language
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

    /// `environment` with what makes zsh or bash report its working folder before each prompt, as fish does on its
    /// own. zsh starts with `ZDOTDIR` at a folder whose `.zshenv` puts back the user's startup files, and bash runs
    /// `PROMPT_COMMAND` unless the user's own startup files replace it.
    static func reportingFolder(_ environment: [String: String], shell: String) -> [String: String] {
        var environment = environment
        switch URL(filePath: shell).lastPathComponent {
        case "zsh":
            let file = zsh.appending(path: ".zshenv")
            if (try? Data(contentsOf: file)) != Data(zshenv.utf8) {
                // A shell whose ZDOTDIR has no .zshenv would skip the user's own, so it starts without one instead.
                do {
                    try FileManager.default.createDirectory(at: zsh, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    try Data(zshenv.utf8).write(to: file, options: .atomic)
                } catch { return environment }
            }
            environment["ZDOTDIR"] = zsh.path
        case "bash":
            environment["PROMPT_COMMAND"] = promptCommand
        default:
            break
        }
        return environment
    }

    /// Where zsh finds the `.zshenv` below, rewritten when the system clears temporary files.
    private static var zsh: URL { FileManager.default.temporaryDirectory.appending(path: "thrush-zsh") }

    /// Runs first in zsh. It leaves `ZDOTDIR` as the user's own `.zshenv` sets it, so zsh reads the rest of their
    /// startup files from there or from home, and reports the folder as a percent-encoded `file` URL in OSC 7.
    private static let zshenv = #"""
        unset ZDOTDIR
        [[ -r ~/.zshenv ]] && source ~/.zshenv
        if [[ -o interactive ]]; then
            __thrush_report_folder() {
                emulate -L zsh -o extended_glob -o no_multibyte
                printf '\e]7;file://%s%s\a' $HOST ${PWD//(#m)[^A-Za-z0-9\/._~-]/%${(l:2::0:)$(([##16] #MATCH))}}
            }
            autoload -Uz add-zsh-hook && add-zsh-hook precmd __thrush_report_folder
        fi

        """#

    /// Reports the folder as zsh does, in a subshell that keeps every variable and `$?` as the user left them, and
    /// in bash 3.2, which macOS ships.
    private static let promptCommand = #"""
        (s=$? LC_ALL=C p=; for ((i = 0; i < ${#PWD}; i++)); do c=${PWD:i:1}; case $c in [-A-Za-z0-9/._~]) p+=$c ;; \#
        *) printf -v c %d "'$c"; printf -v c %%%02X $((c & 255)); p+=$c ;; esac; done; \#
        printf '\e]7;file://%s%s\a' "$HOSTNAME" "$p"; exit $s)
        """#
}
#endif
