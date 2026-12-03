#!/bin/sh
# Keeps the conformance cases in sync with the pinned reference emulator. Every conformance case replays
# through the reference, and the check fails if a generated case would change. Then a terminal resumes from
# ThrushCore's replay after every write and resize of each case, in ThrushCore and in the reference, and the
# check fails if either shows anything the live terminal doesn't. Then the Swift conformance tests replay every
# case through ThrushCore.
#
#   scripts/sync-conformance.sh [--write]
#
# The reference is the exact npm packages in Tests/Fixtures/reference/package.json, installed from its lockfile.
# --write regenerates the files instead of checking them, and lists the known gaps and reference defects
# from a release build of ConformanceRunner.
set -eu
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

check=--check
case "${1-}" in
    '') ;;
    --write) check= ;;
    *) echo "Usage: scripts/sync-conformance.sh [--write]" >&2; exit 64 ;;
esac

bun install --cwd Tests/Fixtures/reference --frozen-lockfile --silent
swift build --product ConformanceRunner -c release
thrush="$(swift build -c release --show-bin-path)/ConformanceRunner"
if [ "$check" ]; then
    bun Tests/Fixtures/reference/conformance/harness.mjs --check
else
    bun Tests/Fixtures/reference/conformance/harness.mjs --thrush "$thrush"
fi
bun Tests/Fixtures/reference/conformance/replays.mjs --thrush "$thrush"
swift test --filter ThrushConformanceTests
