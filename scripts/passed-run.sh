#!/bin/bash
# Prints the id of the run that proves a commit for its release, and fails, naming what's missing, without one. That's
# the newest run of a workflow on main at or below the commit, which must have passed. A run titled TITLE was dispatched
# and any other was pushed. The commits after the run may change only what it doesn't check: with --ignoring, files that
# match the patterns a workflow's push ignores, with --watching, files outside the paths it runs for, and otherwise
# Markdown and images. While that run is still going, it exits 75.
#   scripts/passed-run.sh WORKFLOW COMMIT [--title TITLE] [--ignoring PATTERN... | --watching PATTERN...]
set -euo pipefail
usage="Usage: scripts/passed-run.sh WORKFLOW COMMIT [--title TITLE] [--ignoring PATTERN... | --watching PATTERN...]"
[[ $# -ge 2 ]] || { echo "$usage" >&2; exit 2; }
workflow=$1 commit=$2
shift 2
title='' event=push ignoring=("**.md" "**.png") watching=()
while (( $# )); do
    case $1 in
        --title) [[ $# -ge 2 ]] || { echo "$usage" >&2; exit 2; }; title=$2 event=workflow_dispatch; shift 2 ;;
        --ignoring) shift; ignoring=("$@"); break ;;
        --watching) shift; watching=("$@"); break ;;
        *) echo "$usage" >&2; exit 2 ;;
    esac
done
repo=${GITHUB_REPOSITORY:-lostintangent/thrush}
name=${title:-$workflow}
missing() { echo "::error title=No passing $name::$1" >&2; exit "${2:-1}"; }
# Whether a file matches any of a workflow's path patterns. A shell pattern's * matches across folders, as ** does in a
# workflow's, and the workflows' patterns use * only as **.
matches() {
    local file=$1 pattern
    shift
    for pattern; do
        [[ $file == $pattern ]] && return 0
    done
    return 1
}

# The newest run on the commit or one of the 100 before it.
ancestors=$(gh api "repos/$repo/commits?sha=$commit&per_page=100" --jq '[.[].sha]')
run=$(gh run list -R "$repo" -w "$workflow" -b main -L 100 --json databaseId,headSha,status,conclusion,event,displayTitle |
    jq -c --arg event "$event" --arg title "$title" --argjson ancestors "$ancestors" \
        'first(.[] | select(.event == $event and (.displayTitle | startswith($title)) and (.headSha | IN($ancestors[]))))')
if [[ -n "$run" ]]; then
    sha=$(jq -r .headSha <<< "$run") id=$(jq -r .databaseId <<< "$run")
    changed=$(gh api "repos/$repo/compare/$sha...$commit" --jq '.files[].filename')
    while read -r file; do
        [[ -n $file ]] || continue
        if (( ${#watching[@]} )); then ! matches "$file" "${watching[@]}"; else matches "$file" "${ignoring[@]}"; fi ||
            missing "Run $id is on ${sha:0:8}, and the commits after it up to ${commit:0:8} change $file, which it checks."
    done <<< "$changed"
    [[ $(jq -r .status <<< "$run") == completed ]] || missing "Run $id on ${sha:0:8} is still going." 75
    [[ $(jq -r .conclusion <<< "$run") == success ]] || missing "Run $id on ${sha:0:8} ended $(jq -r .conclusion <<< "$run")."
    echo "$name passed on ${sha:0:8} in run $id." >&2
    echo "$id"
    exit 0
fi
missing "No $event run of $workflow on main is at or below ${commit:0:8}."
