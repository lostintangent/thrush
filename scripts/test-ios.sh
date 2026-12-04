#!/bin/bash
# Runs the UIKit and Metal tests on an iPhone simulator. Without a UDID, it uses the
# iPhone Duo named "Thrush tests" on the newest iOS 27 runtime, and creates and boots it when needed.
#   scripts/test-ios.sh [SIMULATOR-UDID]
set -euo pipefail
# One heavy run at a time on this Mac. Another waits here for the run before it, rather than both starving for cores
# and timing out. The kernel releases the lock when the run ends, however it ends.
lock=/tmp/thrush-heavy-tests.lock
if [[ -z "${THRUSH_HOLDS_HEAVY_LOCK:-}" ]]; then
    export THRUSH_HOLDS_HEAVY_LOCK=1
    lockf -s -t 0 "$lock" true 2>/dev/null || echo "Waiting for another test-browsers, test-ios or test-e2e run on this Mac." >&2
    exec lockf -k "$lock" "$0" "$@"
fi
usage="Usage: scripts/test-ios.sh [SIMULATOR-UDID]"
root=$(cd "$(dirname "$0")/.." && pwd)
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
case $# in
    0)
        read -r runtime udid < <(xcrun simctl list --json | python3 -c '
import json, sys
listing = json.load(sys.stdin)
runtimes = [r for r in listing["runtimes"] if r["isAvailable"] and r["name"].startswith("iOS 27.")
            and any(t["name"] == "iPhone Duo" for t in r["supportedDeviceTypes"])]
runtime = max(runtimes, key=lambda r: tuple(map(int, r["version"].split("."))))["identifier"]
devices = [d["udid"] for d in listing["devices"].get(runtime, []) if d["name"] == "Thrush tests" and d["isAvailable"]]
print(runtime, devices[0] if devices else "")')
        if [[ -z "$udid" ]]; then udid=$(xcrun simctl create "Thrush tests" "iPhone Duo" "$runtime"); fi
        xcrun simctl bootstatus "$udid" -b >/dev/null
        ;;
    1)
        [[ $1 =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]] || { echo "$usage" >&2; exit 2; }
        udid=$1
        ;;
    *) echo "$usage" >&2; exit 2 ;;
esac

package=$(mktemp -d "${TMPDIR:-/tmp}/thrush-test-ios.XXXXXX")
trap 'rm -rf "$package"' EXIT
ln -s "$root/Sources" "$package/Sources"
ln -s "$root/Tests" "$package/Tests"

# Xcode's package-wide scheme includes the Mac-only benchmark executable. Use the
# same sources and fixtures with only the targets needed by these tests.
cat > "$package/Package.swift" <<'SWIFT'
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "ThrushVerification",
    platforms: [.iOS("27.2")],
    products: [.library(name: "Thrush", targets: ["Thrush"])],
    targets: [
        .target(name: "ThrushCore"),
        .target(name: "ThrushProtocol", dependencies: ["ThrushCore"]),
        .target(name: "Thrush", dependencies: ["ThrushCore", "ThrushProtocol"]),
        .target(name: "ThrushFixtures", dependencies: ["ThrushCore"], path: "Tests/Fixtures",
                exclude: ["reference"], resources: [.copy("recordings")]),
        .testTarget(name: "ThrushTests", dependencies: ["Thrush", "ThrushCore", "ThrushFixtures"]),
    ],
    swiftLanguageModes: [.v6]
)
SWIFT

cd "$package"
xcodebuild -scheme ThrushVerification \
    -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath "$root/.build/ios/$udid" \
    -parallel-testing-enabled NO test
