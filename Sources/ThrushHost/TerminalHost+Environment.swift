#if os(macOS)
import Darwin
import Foundation

extension TerminalHost {
    /// What a login gives every app, which the user's login shell builds on, so a shell looks the same whoever
    /// started the host. It keeps only the agent's socket, the text encoding and a language from `process`.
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

    /// `environment` with what makes zsh or bash report its working folder before each prompt, as fish does on its
    /// own. zsh starts with `ZDOTDIR` at a folder whose `.zshenv` puts back the user's startup files, along with any
    /// `ZDOTDIR` that came in, and bash runs `PROMPT_COMMAND` unless the user's own startup files replace it.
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
            if let folder = environment["ZDOTDIR"] { environment["THRUSH_ZDOTDIR"] = folder }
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

    /// Runs first in zsh, and reports the folder as a percent-encoded `file` URL in OSC 7. It hooks the report without
    /// `autoload`, before the user's own `.zshenv` runs, so that file's `fpath` or aliases can't stop it. Then it puts
    /// back the `ZDOTDIR` that came in, or none, and leaves it as their `.zshenv` sets it, so zsh reads the rest of
    /// their startup files from there or from home.
    private static let zshenv = #"""
        if [[ -o interactive ]]; then
            __thrush_report_folder() {
                emulate -L zsh -o extended_glob -o no_multibyte
                printf '\e]7;file://%s%s\a' $HOST ${PWD//(#m)[^A-Za-z0-9\/._~-]/%${(l:2::0:)$(([##16] #MATCH))}}
            }
            precmd_functions+=(__thrush_report_folder)
        fi
        if (( ${+THRUSH_ZDOTDIR} )); then
            ZDOTDIR=$THRUSH_ZDOTDIR
            unset THRUSH_ZDOTDIR
        else
            unset ZDOTDIR
        fi
        [[ -r ${ZDOTDIR:-$HOME}/.zshenv ]] && source ${ZDOTDIR:-$HOME}/.zshenv

        """#

    /// Reports the folder as zsh does, in a subshell that keeps every variable and `$?` as the user left them, and
    /// in bash 3.2, which macOS ships. A subshell still inherits the user's `set -u`, `readonly` and `declare -i`, so
    /// it names its own variables and reads `HOSTNAME` with a default.
    private static let promptCommand = #"""
        (__thrush_s=$? LC_ALL=C __thrush_p=; for ((__thrush_i = 0; __thrush_i < ${#PWD}; __thrush_i++)); do \#
        __thrush_c=${PWD:__thrush_i:1}; case $__thrush_c in [-A-Za-z0-9/._~]) __thrush_p+=$__thrush_c ;; \#
        *) printf -v __thrush_c %d "'$__thrush_c"; printf -v __thrush_c %%%02X $((__thrush_c & 255)); \#
        __thrush_p+=$__thrush_c ;; esac; done; printf '\e]7;file://%s%s\a' "${HOSTNAME:-}" "$__thrush_p"; \#
        exit $__thrush_s)
        """#
}
#endif
