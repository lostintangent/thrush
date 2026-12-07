# bash runs this before each prompt as PROMPT_COMMAND, unless the user's own startup files replace it rather than add
# to it. It reports the folder as a percent-encoded file URL in OSC 7, in a subshell that keeps every variable and $?
# as the user left them, and in bash 3.2, which macOS ships. A subshell still inherits the user's set -u, readonly
# and declare -i, so it names its own variables and reads HOSTNAME with a default.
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
    printf '\e]7;file://%s%s\a' "${HOSTNAME:-}" "$__thrush_p"
    exit $__thrush_s
)
