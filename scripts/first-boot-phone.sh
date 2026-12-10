#!/bin/bash
# Keeps an iPhone Duo that has booted once in CI's Actions cache, for the iPhone tests on a hosted Mac. A new phone
# there boots for about 2 minutes and keeps the simulator busy for 2 more before the tests can start, and a phone
# restored from the cache skips most of that. It's saved straight after its first boot, before any test runs on it, so
# it has no app, no app data and no setting a test changed. It's named "Thrush tests", the phone test-ios.sh looks for.
#   scripts/first-boot-phone.sh key       prints the cache key, from the runner image, Xcode and the iOS runtime
#   scripts/first-boot-phone.sh save      boots a new phone once and copies it to .build/phone
#   scripts/first-boot-phone.sh restore   adds the copy in .build/phone to the simulator's phones and prints its UDID
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
devices="$HOME/Library/Developer/CoreSimulator/Devices"
saved=.build/phone

# Prints the newest iOS 27 runtime that has an iPhone Duo, as its identifier and its build.
runtime() {
    xcrun simctl list runtimes --json | python3 -c '
import json, sys
runtimes = [r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and r["name"].startswith("iOS 27.")
            and any(t["name"] == "iPhone Duo" for t in r["supportedDeviceTypes"])]
newest = max(runtimes, key=lambda r: tuple(map(int, r["version"].split("."))))
print(newest["identifier"], newest["buildversion"])'
}

seconds() { echo "$(( $(date +%s) - $1 )) s"; }

case "${1:-}" in
    key)
        read -r _ build < <(runtime)
        xcode=$(plutil -extract ProductBuildVersion raw "$DEVELOPER_DIR/../version.plist")
        echo "phone-${ImageOS:-local}-${ImageVersion:-local}-$xcode-$build"
        ;;
    save)
        read -r identifier _ < <(runtime)
        udid=$(xcrun simctl create "Thrush tests" "iPhone Duo" "$identifier")
        # The slide-to-type introduction can cover a new phone's keyboard, so the phone has seen it before it boots.
        preferences="$devices/$udid/data/Library/Preferences"
        mkdir -p "$preferences"
        plutil -create xml1 "$preferences/com.apple.keyboard.preferences.plist"
        plutil -insert DidShowContinuousPathIntroduction -bool YES "$preferences/com.apple.keyboard.preferences.plist"
        start=$(date +%s)
        xcrun simctl bootstatus "$udid" -b >/dev/null
        echo "Booted $udid in $(seconds "$start")"
        # Listing the apps waits for installd's first registration of the runtime's own, so the saved phone has done it.
        start=$(date +%s)
        xcrun simctl listapps "$udid" >/dev/null
        echo "Listed its apps in $(seconds "$start")"
        xcrun simctl shutdown "$udid"
        rm -rf "$saved"
        mkdir -p "$saved"
        cp -cR "$devices/$udid" "$saved/$udid"
        echo "Kept $(du -sh "$saved/$udid" | cut -f1) in $saved"
        ;;
    restore)
        udid=$(basename "$(ls -d "$saved"/*-*-*-*-*)")
        [[ ! -e "$devices/$udid" ]] || { echo "$udid is already one of this Mac's phones." >&2; exit 1; }
        mv "$saved/$udid" "$devices/$udid"
        # CoreSimulatorService reads the phones when it starts, so a running service starts again to find this one.
        if ! xcrun simctl list devices | grep -q "$udid"; then
            killall -9 com.apple.CoreSimulator.CoreSimulatorService 2>/dev/null || true
            xcrun simctl list devices | grep -q "$udid" || { echo "The simulator didn't find $udid." >&2; exit 1; }
        fi
        keyboard="$devices/$udid/data/Library/Preferences/com.apple.keyboard.preferences.plist"
        shown=$(plutil -extract DidShowContinuousPathIntroduction raw "$keyboard" 2>/dev/null || echo no)
        echo "Added $udid, which has shown slide-to-type's introduction: $shown" >&2
        echo "$udid"
        ;;
    *) echo "Usage: scripts/first-boot-phone.sh key|save|restore" >&2; exit 2 ;;
esac
