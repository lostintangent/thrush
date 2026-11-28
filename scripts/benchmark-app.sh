#!/bin/bash
# Benchmark drawing and typing in the packaged end-to-end test app, on this Mac or on a fresh iPhone simulator.
# The app prints its measured values and writes app.json to the output directory, .build/benchmarks by default.
set -euo pipefail
cd "$(dirname "$0")/.."
usage="Usage: scripts/benchmark-app.sh mac|simulator [OUTPUT_DIR]"
platform=${1:-}
[[ "$platform" == mac || "$platform" == simulator ]] || { echo "$usage" >&2; exit 2; }
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "${2:-.build/benchmarks}"
out=$(cd "${2:-.build/benchmarks}" && pwd)
rm -f "$out/app.json"
scripts/build-app.sh e2e "$platform"
app="$PWD/.build/e2e/$platform/Thrush.app"

server=
device=
finish() {
    if [[ -n "$server" ]]; then kill "$server" 2>/dev/null && wait "$server" 2>/dev/null || true; fi
    if [[ -n "$device" ]]; then
        xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
        xcrun simctl delete "$device" >/dev/null 2>&1 || true
    fi
}
trap finish EXIT

if [[ "$platform" == simulator ]]; then
    device=$(xcrun simctl create "Thrush benchmark" "iPhone Duo")
    # A new phone covers its keyboard with the slide-to-type introduction.
    defaults write "$HOME/Library/Developer/CoreSimulator/Devices/$device/data/Library/Preferences/com.apple.keyboard.preferences" \
        DidShowContinuousPathIntroduction -bool true
    xcrun simctl bootstatus "$device" -b >/dev/null
    xcrun simctl install "$device" "$app"
fi

THRUSH_HOST=127.0.0.1 THRUSH_PORT=0 bun Tests/E2E/peers/mock-server.ts >"$out/mock-server.log" 2>&1 &
server=$!
endpoint=
# Bun has taken over a minute to listen on a hosted runner that just booted a simulator.
deadline=$((SECONDS + 180))
until [[ -n "$endpoint" ]]; do
    kill -0 "$server" 2>/dev/null || { cat "$out/mock-server.log" >&2; exit 1; }
    (( SECONDS < deadline )) || { echo "The mock server didn't listen within 180 s." >&2; exit 1; }
    sleep 0.25
    endpoint=$(sed -n 's|^Thrush mock server listening at \(http://127\.0\.0\.1:[0-9]*\)$|\1|p' "$out/mock-server.log")
done

# Waits for a file the app writes, and stops at the first failure it reports.
wait_for() {
    local deadline=$((SECONDS + $2))
    until [[ -f "$1" ]]; do
        if [[ -f "$failure" ]]; then cat "$failure" >&2; exit 1; fi
        kill -0 "$launched" 2>/dev/null || { echo "The app exited before writing $(basename "$1"). See $out/app.log." >&2; exit 1; }
        (( SECONDS < deadline )) || { echo "The app didn't write $(basename "$1") within $2 s." >&2; exit 1; }
        sleep 0.25
    done
}

options=(--endpoint "$endpoint" --test prompt)
if [[ "$platform" == mac ]]; then
    report="$out/app.json"
    failure="$out/app-error.txt"
    rm -f "$failure"
    "$app/Contents/MacOS/ThrushE2E" -NSAppSleepDisabled YES --benchmark "$report" "${options[@]}" 2>"$out/app.log" &
    launched=$!
    wait_for "$report" 240
    wait "$launched"
else
    identifier=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
    documents="$(xcrun simctl get_app_container "$device" "$identifier" data)/Documents"
    report="$documents/app.json"
    failure="$documents/app-error.txt"
    xcrun simctl launch --console --terminate-running-process "$device" "$identifier" --benchmark "${options[@]}" 2>"$out/app.log" &
    launched=$!
    # The app backgrounds itself on the Mac. Here Settings comes forward, and once the app has
    # recorded its frame count in the background, it returns.
    wait_for "$report.background-ready" 150
    xcrun simctl launch "$device" com.apple.Preferences >/dev/null
    wait_for "$report.background-entered" 70
    sleep 2
    xcrun simctl launch "$device" "$identifier" >/dev/null
    wait_for "$report" 90
    cp "$report" "$out/app.json"
    xcrun simctl terminate "$device" "$identifier"
    wait "$launched" || true
fi
echo "Report $out/app.json"
