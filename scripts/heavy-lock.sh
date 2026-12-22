#!/usr/bin/env bash
# Runs a command while holding this Mac's lock for heavy work, as in `scripts/heavy-lock.sh swift test`. Another waits
# here for the run before it, rather than both starving for cores and timing out. The kernel releases the lock when the
# run ends, however it ends. test-browsers, test-ios and test-e2e run themselves through this, and one inside a run
# that already holds the lock goes straight on.
#
# Taking the lock with lockf yourself deadlocks a script inside it that takes the lock too, and lockf without -k
# deletes the file, so whoever was waiting on it and whoever comes next run at the same time.
(( $# )) || { echo "Usage: scripts/heavy-lock.sh COMMAND [ARGUMENTS...]" >&2; exit 64; }
[[ -z "${THRUSH_HOLDS_HEAVY_LOCK:-}" ]] || exec "$@"
export THRUSH_HOLDS_HEAVY_LOCK=1
lock=/tmp/thrush-heavy-tests.lock
lockf -k -s -t 0 "$lock" true 2>/dev/null || echo "Waiting for another heavy run on this Mac." >&2
exec lockf -k "$lock" "$@"
