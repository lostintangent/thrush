# test-browsers, test-ios and test-e2e source this, so one heavy run at a time takes this Mac. Another waits here for
# the run before it, rather than both starving for cores and timing out. The kernel releases the lock when the run
# ends, however it ends.
lock=/tmp/thrush-heavy-tests.lock
if [[ -z "${THRUSH_HOLDS_HEAVY_LOCK:-}" ]]; then
    export THRUSH_HOLDS_HEAVY_LOCK=1
    lockf -s -t 0 "$lock" true 2>/dev/null || echo "Waiting for another test-browsers, test-ios or test-e2e run on this Mac." >&2
    exec lockf -k "$lock" "$0" "$@"
fi
