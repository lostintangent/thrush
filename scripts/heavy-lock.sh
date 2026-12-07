#!/usr/bin/env bash
# test-browsers, test-ios and test-e2e source this, so one heavy run at a time takes this Mac. Another waits here for
# the run before it, rather than both starving for cores and timing out. The kernel releases the lock when the run
# ends, however it ends.
#
# To queue any other heavy work behind the same lock, run it through this script, as in `scripts/heavy-lock.sh swift
# test`. Taking the lock with lockf yourself deadlocks a script inside it that takes the lock too, and lockf without
# -k deletes the file, so whoever was waiting on it and whoever comes next run at the same time.
lock=/tmp/thrush-heavy-tests.lock
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    (( $# )) || { echo "Usage: scripts/heavy-lock.sh COMMAND [ARGUMENTS...]" >&2; exit 64; }
    [[ -n "${THRUSH_HOLDS_HEAVY_LOCK:-}" ]] && exec "$@"
    export THRUSH_HOLDS_HEAVY_LOCK=1
    lockf -k -s -t 0 "$lock" true 2>/dev/null || echo "Waiting for another heavy run on this Mac." >&2
    exec lockf -k "$lock" "$@"
fi
if [[ -z "${THRUSH_HOLDS_HEAVY_LOCK:-}" ]]; then
    export THRUSH_HOLDS_HEAVY_LOCK=1
    lockf -k -s -t 0 "$lock" true 2>/dev/null || echo "Waiting for another test-browsers, test-ios or test-e2e run on this Mac." >&2
    exec lockf -k "$lock" "$0" "$@"
fi
