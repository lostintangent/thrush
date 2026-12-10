#!/bin/bash
# Prints the id of the run that proves a commit for its release, and fails, naming what's missing, without one. That's
# the newest run of a workflow on main at or below the commit. A push run counts from the newest commit at or below it
# that ran the workflow, since GitHub runs a workflow only for the changes it watches. A dispatched run must be titled
# TITLE, and the commits after it may change only Markdown and images. Either must have passed.
#   scripts/passed-run.sh WORKFLOW COMMIT push|dispatch [TITLE]
set -euo pipefail
usage="Usage: scripts/passed-run.sh WORKFLOW COMMIT push|dispatch [TITLE]"
[[ $# -ge 3 ]] || { echo "$usage" >&2; exit 2; }
workflow=$1 commit=$2 kind=$3 title=${4:-}
case $kind in
    push) event=push ;;
    dispatch) event=workflow_dispatch ;;
    *) echo "$usage" >&2; exit 2 ;;
esac
repo=${GITHUB_REPOSITORY:-lostintangent/thrush}
name="${title:-$workflow}"
missing() { echo "::error title=No passing $name::$1" >&2; exit 1; }

runs=$(gh run list -R "$repo" -w "$workflow" -b main -L 100 --json databaseId,headSha,status,conclusion,event,displayTitle |
    jq -c --arg event "$event" --arg title "$title" \
        '.[] | select(.event == $event and (.displayTitle | startswith($title)))')
while read -r run; do
    [[ -n "$run" ]] || continue
    sha=$(jq -r .headSha <<< "$run")
    compare=$(gh api "repos/$repo/compare/$sha...$commit" --jq '{status, files: [.files[].filename]}')
    case $(jq -r .status <<< "$compare") in identical | ahead) ;; *) continue ;; esac
    id=$(jq -r .databaseId <<< "$run")
    if [[ $kind == dispatch ]] && jq -e '.files | any(test("\\.(md|png)$") | not)' <<< "$compare" >/dev/null; then
        missing "Run $id passed on ${sha:0:8}, but the commits after it up to ${commit:0:8} change more than docs."
    fi
    [[ $(jq -r .status <<< "$run") == completed ]] || missing "Run $id on ${sha:0:8} is still going."
    [[ $(jq -r .conclusion <<< "$run") == success ]] || missing "Run $id on ${sha:0:8} ended $(jq -r .conclusion <<< "$run")."
    echo "$name passed on ${sha:0:8} in run $id." >&2
    echo "$id"
    exit 0
done <<< "$runs"
missing "No $event run of $workflow on main is at or below ${commit:0:8}."
