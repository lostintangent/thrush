#!/bin/bash
# Prints the id of the run that proves a commit for its release, and fails, naming what's missing, without one. That's
# the newest run of a workflow on main at or below the commit, which must have passed. With a TITLE it's a run that was
# dispatched under that title, and otherwise one that was pushed. The commits after the run may change only files whose
# push runs no check: by the workflow's own push filter, or by CI's for a workflow that's only dispatched. It reads
# the filters with yq, which GitHub's runners have and a Mac may not.
#   scripts/passed-run.sh WORKFLOW COMMIT [TITLE]
set -euo pipefail
[[ $# -ge 2 ]] || { echo "Usage: scripts/passed-run.sh WORKFLOW COMMIT [TITLE]" >&2; exit 2; }
workflow=$1 commit=$2 title=${3:-}
event=push filter=$workflow
if [[ -n "$title" ]]; then event=workflow_dispatch filter=ci.yml; fi
missing() { echo "::error title=No passing ${title:-$workflow}::$1" >&2; exit 1; }

# The newest run on the commit or one of the 100 before it.
ancestors=$(git rev-list -101 "$commit" | jq -R . | jq -cs .)
run=$(gh run list -w "$workflow" -b main -L 100 --json databaseId,headSha,status,conclusion,event,displayTitle |
    jq -r --arg event "$event" --arg title "$title" --argjson ancestors "$ancestors" \
        'first(.[] | select(.event == $event and (.displayTitle | startswith($title)) and (.headSha | IN($ancestors[]))))
            | "\(.databaseId) \(.headSha) \(if .status == "completed" then "ended " + .conclusion else "is still going" end)"')
[[ -n "$run" ]] || missing "No $event run of $workflow on main is at or below ${commit:0:8}."
read -r id sha result <<< "$run"

# Git matches a path as a workflow's filter does, where * crosses folders. Patterns reach it as written, not as the
# checkout's files they match.
set -f
IFS=$'\n' checked=($(yq '.on.push | (.paths // ["."]) + (.paths-ignore // [] | map(":!" + .)) | .[]' ".github/workflows/$filter"))
changed=$(git diff --name-only "$sha" "$commit" -- "${checked[@]}")
[[ -z "$changed" ]] ||
    missing "Run $id is on ${sha:0:8}, and the commits after it up to ${commit:0:8} change ${changed%%$'\n'*}, which it checks."
[[ "$result" == "ended success" ]] || missing "Run $id on ${sha:0:8} $result."
echo "${title:-$workflow} passed on ${sha:0:8} in run $id." >&2
echo "$id"
