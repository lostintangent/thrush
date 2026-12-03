#!/bin/bash
# Compares the browser view with the Mac view in Chromium, WebKit and Firefox. The Mac view draws every program
# capture at each checkpoint in both default themes. Then each browser draws the same frames with
# Wasm/out/package/thrush.wasm, which Wasm/build.sh writes, and every frame must match the Mac's. Name browsers to run
# only those, and pass --all to keep an image of every frame. Images of the frames that differ go to
# .build/browser/<browser>.
set -euo pipefail
cd "$(dirname "$0")/.."
references="$PWD/.build/browser/mac"
rm -rf "$references"
THRUSH_BROWSER_REFERENCES="$references" swift test --filter writesTheBrowserViewsReferences
cd Wasm
bun install --frozen-lockfile --silent
bunx playwright-core install chromium webkit firefox
bun test/browser/run.ts "$references" "$@"
