#!/bin/bash
# Prints the id of the run that proves a commit for its release, and fails, naming what's missing, without one. That's
# the newest run of a workflow on main at or below the commit, which must have passed. A run titled TITLE was dispatched
# and any other was pushed. The commits after the run may change only what it doesn't check: Markdown and images, or
# with --watching, anything outside the paths a workflow runs for. While that run is still going, it exits 75.
#   scripts/passed-run.sh WORKFLOW COMMIT [--title TITLE] [--watching PATH...]
set -euo pipefail
usage="Usage: scripts/passed-run.sh WORKFLOW COMMIT [--title TITLE] [--watching PATH...]"
[[ $# -ge 2 ]] || { echo "$usage" >&2; exit 2; }
workflow=$1 commit=$2
shift 2
title='' event=push watching=()
while (( $# )); do
    case $1 in
        --title) [[ $# -ge 2 ]] || { echo "$usage" >&2; exit 2; }; title=$2 event=workflow_dispatch; shift 2 ;;
        --watching) shift; watching=("$@"); break ;;
        *) echo "$usage" >&2; exit 2 ;;
    esac
done
repo=${GITHUB_REPOSITORY:-lostintangent/thrush}
name=${title:-$workflow}
missing() { echo "::error title=No passing $name::$1" >&2; exit "${2:-1}"; }
paths=$(jq -cn '$ARGS.positional' --args ${watching[@]+"${watching[@]}"})

# The newest run on the commit or one of the 100 before it.
ancestors=$(gh api "repos/$repo/commits?sha=$commit&per_page=100" --jq '[.[].sha]')
run=$(gh run list -R "$repo" -w "$workflow" -b main -L 100 --json databaseId,headSha,status,conclusion,event,displayTitle |
    jq -c --arg event "$event" --arg title "$title" --argjson ancestors "$ancestors" \
        'first(.[] | select(.event == $event and (.displayTitle | startswith($title)) and (.headSha | IN($ancestors[]))))')
if [[ -n "$run" ]]; then
    sha=$(jq -r .headSha <<< "$run") id=$(jq -r .databaseId <<< "$run")
    compare=$(gh api "repos/$repo/compare/$sha...$commit" --jq '{files: [.files[].filename]}')
    if ! jq -e --argjson paths "$paths" '.files | all(. as $file | if $paths == [] then $file | test("\\.(md|png)$")
            else $paths | all(. as $path | if ($path | endswith("/**")) then ($file | startswith($path[:-2]) | not)
                else $file != $path end) end)' \
            <<< "$compare" > /dev/null; then
        missing "Run $id is on ${sha:0:8}, and the commits after it up to ${commit:0:8} change what it checks."
    fi
    [[ $(jq -r .status <<< "$run") == completed ]] || missing "Run $id on ${sha:0:8} is still going." 75
    [[ $(jq -r .conclusion <<< "$run") == success ]] || missing "Run $id on ${sha:0:8} ended $(jq -r .conclusion <<< "$run")."
    echo "$name passed on ${sha:0:8} in run $id." >&2
    echo "$id"
    exit 0
fi
missing "No $event run of $workflow on main is at or below ${commit:0:8}."
