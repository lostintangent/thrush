#!/bin/bash
# Keeps the conformance cases in sync with the pinned reference emulator. Every conformance case runs
# through the reference, and the check fails if a generated case would change. Then a terminal resumes from
# ThrushCore's replay after every write and resize of each case, in ThrushCore and in the reference, and the
# check fails if either shows anything the live terminal doesn't. `swift test` runs every case through ThrushCore.
# It builds only ThrushCore and the fixtures, so it runs on Linux too.
#
#   scripts/sync-conformance.sh [--write]
#
# The reference is the exact npm packages in Tests/Fixtures/reference/package.json, installed from its lockfile.
# --write regenerates the cases instead of checking them, and the lists of known gaps and reference defects.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "$(uname)" = Darwin ]; then export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"; fi

case "${1-}" in
    ''|--write) ;;
    *) echo "Usage: scripts/sync-conformance.sh [--write]" >&2; exit 64 ;;
esac

harness=Tests/Fixtures/reference/conformance
bun install --cwd Tests/Fixtures/reference --frozen-lockfile --silent
swift build --product ConformanceRunner -c release
thrush="$(swift build -c release --show-bin-path)/ConformanceRunner"
if [ "${1-}" ]; then
    bun $harness/harness.mjs
    "$thrush" lists
else
    bun $harness/harness.mjs --check
fi
"$thrush" replays | bun $harness/replays.mjs
