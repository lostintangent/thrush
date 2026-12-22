#!/bin/bash
# Runs the UIKit and Metal tests on an iPhone simulator. Without a UDID, it uses the
# iPhone Duo named "Thrush tests" on the newest iOS 27 runtime, and creates and boots it when needed.
# SwiftPM builds the tests and the simulator's own xctest runs them. On a fresh hosted Mac, xcodebuild and
# xcrun's lookup of the simulator's SDK both wait minutes while a phone boots, so the phone boots last.
#   scripts/test-ios.sh [SIMULATOR-UDID]
set -euo pipefail
[[ -n "${THRUSH_HOLDS_HEAVY_LOCK:-}" ]] || exec "$(dirname "$0")/heavy-lock.sh" "$0" "$@"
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
        ;;
    1)
        [[ $1 =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]] || { echo "$usage" >&2; exit 2; }
        udid=$1
        ;;
    *) echo "$usage" >&2; exit 2 ;;
esac

# The package's Mac-only executables don't build for iPhone, so these tests build in a package of
# the same sources and fixtures with only the targets they need, kept in one place so a run builds
# only what changed since the last.
package="$root/.build/ios/package"
rm -rf "$package"
mkdir -p "$package"
ln -s "$root/Sources" "$package/Sources"
ln -s "$root/Tests" "$package/Tests"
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
        .testTarget(name: "ThrushTests", dependencies: ["Thrush", "ThrushCore", "ThrushFixtures"],
                    swiftSettings: [.defaultIsolation(MainActor.self)]),
    ],
    swiftLanguageModes: [.v6]
)
SWIFT

platform=$(xcrun --sdk iphonesimulator --show-sdk-platform-path)
frameworks="$platform/Developer/Library/Frameworks" libraries="$platform/Developer/usr/lib"
build=(swift build --package-path "$package" --scratch-path "$root/.build/ios/build"
    --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" --triple "$(uname -m)-apple-ios27.2-simulator"
    -Xswiftc -F -Xswiftc "$frameworks" -Xswiftc -I -Xswiftc "$libraries"
    -Xlinker -F -Xlinker "$frameworks" -Xlinker -L -Xlinker "$libraries")
"${build[@]}" --build-tests
tests="$("${build[@]}" --show-bin-path)/ThrushTests.xctest"
xcrun simctl bootstatus "$udid" -b >/dev/null
SIMCTL_CHILD_DYLD_FRAMEWORK_PATH="$frameworks" SIMCTL_CHILD_DYLD_LIBRARY_PATH="$libraries" \
    xcrun simctl spawn "$udid" "$platform/Developer/Library/Xcode/Agents/xctest" "$tests"
