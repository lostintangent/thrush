#!/bin/bash
# Runs the integration tests. The Swift client meets Bun peers for its first bytes and its connection
# lifecycle, replays the recorded shell, Vim and Codex workflows, and drives the standalone server's real
# shells. The sample, a separate package that depends only on the public Thrush product, builds for Mac,
# iPhone Simulator and iPhone. Name parts to run only those.
#   scripts/test-integration.sh [websocket] [workflows] [pty] [sample]
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
usage="Usage: scripts/test-integration.sh [websocket] [workflows] [pty] [sample]"
parts=("$@")
if [[ ${#parts[@]} == 0 ]]; then parts=(websocket workflows pty sample); fi
for part in "${parts[@]}"; do
    [[ "$part" =~ ^(websocket|workflows|pty|sample)$ ]] || { echo "$usage" >&2; exit 2; }
done

# Builds the Swift client in a configuration and prints its path.
client() {
    swift build -c "$1" --product ThrushIntegration >&2
    echo "$(swift build -c "$1" --show-bin-path)/ThrushIntegration"
}

for part in "${parts[@]}"; do
    echo "== $part" >&2
    case "$part" in
        websocket)
            bin=$(client debug)
            bun Tests/Integration/peers/first-bytes.ts "$bin"
            bun Tests/Integration/peers/lifecycle.ts "$bin" ;;
        workflows)
            bun test Tests/Integration/peers/workflow.test.ts
            bun Tests/Integration/peers/workflow.ts "$(client debug)" ;;
        pty)
            swift build -c release --product ThrushServer
            python3 -B Tests/Integration/pty/run.py "$(client release)" ;;
        sample)
            # Each build has its own scratch path, so the three build side by side.
            scripts/build-app.sh sample mac & mac=$!
            scripts/build-app.sh sample simulator & simulator=$!
            # An app for a physical iPhone needs a provisioning profile, so that build stops at linking.
            xcrun swift build -c release --package-path examples/swiftui --scratch-path .build/sample/swiftpm/iphoneos \
                --sdk "$(xcrun --sdk iphoneos --show-sdk-path)" --triple arm64-apple-ios27.2 \
                --explicit-target-dependency-import-check error --product Sample & iphone=$!
            failed=0
            for build in $mac $simulator $iphone; do wait $build || failed=1; done
            (( failed == 0 )) ;;
    esac
done
