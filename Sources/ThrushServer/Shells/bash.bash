# bash runs this before each prompt as PROMPT_COMMAND, unless the user's own startup files replace it rather than add
# to it. It ends the last command with its exit status and marks where the prompt starts, in OSC 133, and reports the
# folder as a percent-encoded file URL in OSC 7. A command the user's files put before it sets the status it reads,
# which hides a failure. The server's PS0 marks where each command's output starts, which bash shows from 4.4, so
# bash 3.2, which macOS ships, marks only its prompts. The script runs in a subshell that keeps every variable and $?
# as the user left them, and in bash 3.2. A subshell still inherits the user's set -u, readonly and declare -i, so it
# names its own variables and reads HOSTNAME with a default.
(
    __thrush_s=$? LC_ALL=C __thrush_p=
    for ((__thrush_i = 0; __thrush_i < ${#PWD}; __thrush_i++)); do
        __thrush_c=${PWD:__thrush_i:1}
        case $__thrush_c in
        [-A-Za-z0-9/._~]) __thrush_p+=$__thrush_c ;;
        *)
            printf -v __thrush_c %d "'$__thrush_c"
            printf -v __thrush_c %%%02X $((__thrush_c & 255))
            __thrush_p+=$__thrush_c
            ;;
        esac
    done
    printf '\e]133;D;%s\a\e]133;A\a\e]7;file://%s%s\a' "$__thrush_s" "${HOSTNAME:-}" "$__thrush_p"
    exit $__thrush_s
)
