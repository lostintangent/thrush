#!/bin/bash
# Times the browser view beside xterm.js with its WebGL addon in Chromium and WebKit, which stands in for Safari, with
# Wasm/out/package, which Wasm/build.ts writes. Pass --rounds or --keys to change how much it measures, and name
# browsers to run only those. The report goes to .build/benchmarks/browser.json.
set -euo pipefail
cd "$(dirname "$0")/../Benchmarks/browser"
bun install --frozen-lockfile --silent
bunx playwright-core install --only-shell chromium webkit
bun run.ts "$@"
