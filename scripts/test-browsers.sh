#!/bin/bash
# Checks the browser view in Chromium and WebKit, which stands in for Safari. The Mac view draws every program capture
# at each checkpoint in both default themes. Then each browser draws the same frames with Wasm/out/package/thrush.wasm,
# which Wasm/build.ts writes, and every frame must match the Mac's. A few frames drawn with Menlo must match across the
# two browsers. In each, the package's TerminalView must pass its checks, and its TerminalSession must resume and hand
# over a real shell that a TerminalHost keeps, and report a host that's full. Name browsers to run only those, and pass
# --all to keep an image of every frame. Images of the frames that differ go to .build/browser/<browser>.
set -euo pipefail
# One heavy run at a time on this Mac. Another waits here for the run before it, rather than both starving for cores
# and timing out. The kernel releases the lock when the run ends, however it ends.
lock=/tmp/thrush-heavy-tests.lock
if [[ -z "${THRUSH_HOLDS_HEAVY_LOCK:-}" ]]; then
    export THRUSH_HOLDS_HEAVY_LOCK=1
    lockf -s -t 0 "$lock" true 2>/dev/null || echo "Waiting for another test-browsers, test-ios or test-e2e run on this Mac." >&2
    exec lockf -k "$lock" "$0" "$@"
fi
cd "$(dirname "$0")/.."
references="$PWD/.build/browser/mac"
rm -rf "$references"
THRUSH_BROWSER_REFERENCES="$references" swift test --filter writesTheBrowserViewsReferences
cd Wasm
bun install --frozen-lockfile --silent
bunx playwright-core install --only-shell chromium webkit
bun test/browser/run.ts "$references" "$@"
