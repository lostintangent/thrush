#!/bin/bash
# Checks the browser view in Chromium and WebKit, which stands in for Safari. The Mac view draws every program capture
# at each checkpoint in both default themes. Then each browser draws the same frames with Wasm/out/package/thrush.wasm,
# which Wasm/build.ts writes, and every frame must match the Mac's. A few frames drawn with Menlo must match across the
# two browsers. In each, the package's TerminalView must pass its checks, and its TerminalClient must resume and hand
# over a real shell that a TerminalServer keeps. Name browsers to run only those, and pass --all to keep an image of
# every frame. Images of the frames that differ go to .build/browser/<browser>.
set -euo pipefail
[[ -n "${THRUSH_HOLDS_HEAVY_LOCK:-}" ]] || exec "$(dirname "$0")/heavy-lock.sh" "$0" "$@"
cd "$(dirname "$0")/.."
references="$PWD/.build/browser/mac"
rm -rf "$references"
THRUSH_BROWSER_REFERENCES="$references" swift test --filter writesTheBrowserViewsReferences
cd Wasm
bun install --frozen-lockfile --silent
bunx playwright-core install --only-shell chromium webkit
bun test/browser/run.ts "$references" "$@"
