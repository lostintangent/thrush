# zsh reads this as its first .zshenv, from the folder the server names as ZDOTDIR. It hooks the folder report before
# the user's own .zshenv runs, without autoload, so that file's fpath or aliases can't stop it. Then it puts back the
# ZDOTDIR that came in as THRUSH_ZDOTDIR, or none, and zsh reads the rest of the user's startup files from there or
# from home.

if [[ -o interactive ]]; then
    # Reports the folder before each prompt as a percent-encoded file URL in OSC 7.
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
