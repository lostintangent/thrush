# zsh reads this as its first .zshenv, from the folder the server names as ZDOTDIR. It adds hooks before the user's
# own .zshenv runs, without autoload, so that file's fpath or aliases can't stop them. Then it puts back the ZDOTDIR
# that came in as THRUSH_ZDOTDIR, or none, and zsh reads the rest of the user's startup files from there or from home.

if [[ -o interactive ]]; then
    # Before each prompt, ends the last command with its exit status and marks where the prompt starts, in OSC 133,
    # and reports the folder as a percent-encoded file URL in OSC 7. zsh gives every precmd hook the command's status.
    # The mark's redraw=1 says zsh draws the whole prompt again when the window resizes.
    __thrush_precmd() {
        local s=$?
        emulate -L zsh -o extended_glob -o no_multibyte
        printf '\e]133;D;%s\a\e]133;A;redraw=1\a\e]7;file://%s%s\a' $s $HOST \
            ${PWD//(#m)[^A-Za-z0-9\/._~-]/%${(l:2::0:)$(([##16] #MATCH))}}
    }
    # Ends the prompt with B, which marks where the command line starts, so a click on it can move the cursor there.
    # A theme can build the prompt in its own precmd hook, so this one adds the mark to whatever prompt it finds and
    # moves itself to run last from the next prompt on.
    __thrush_prompt_end() {
        [[ -o prompt_percent && $PS1 != *$'\e]133;B\a'* ]] && PS1+=$'%{\e]133;B\a%}'
        [[ ${precmd_functions[-1]} == __thrush_prompt_end ]] ||
            precmd_functions=(${precmd_functions:#__thrush_prompt_end} __thrush_prompt_end)
    }
    # Marks where a command's output starts, once zsh has read the command and before it runs.
    __thrush_preexec() { printf '\e]133;C\a' }
    precmd_functions+=(__thrush_precmd __thrush_prompt_end)
    preexec_functions+=(__thrush_preexec)
fi
if (( ${+THRUSH_ZDOTDIR} )); then
    ZDOTDIR=$THRUSH_ZDOTDIR
    unset THRUSH_ZDOTDIR
else
    unset ZDOTDIR
fi
[[ -r ${ZDOTDIR:-$HOME}/.zshenv ]] && source ${ZDOTDIR:-$HOME}/.zshenv
