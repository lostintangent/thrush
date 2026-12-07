#!/bin/bash
# Build the sample app, Thrush for Mac, its benchmark build, or the end-to-end test app that mounts the sample's window,
# and wrap it in a launchable application. A package's Info.plist adds to the bundle's, its Resources folder joins the
# bundle's, and its Thrush.entitlements signs it under the hardened runtime, as notarization requires, in every build. A
# release names its Developer ID in CODESIGN_IDENTITY and its version in THRUSH_VERSION, and any other build takes the
# version of the latest release it holds.
set -euo pipefail
cd "$(dirname "$0")/.."
usage="Usage: scripts/build-app.sh sample|e2e mac|simulator, or scripts/build-app.sh app|benchmark mac"
kind=${1:-}
platform=${2:-}
case "$kind" in
    sample) package=examples/swiftui; product=Sample; name=Sample ;;
    # Thrush for Mac's executable is also its server and each shell's supervisor, so Activity Monitor shows them as Thrush.
    app) package=App; product=ThrushDesktop; name=Thrush; [[ "$platform" == mac ]] || { echo "$usage" >&2; exit 2; } ;;
    # The same app with the benchmark scripts/bench-app.sh plays, which Thrush.app ships none of.
    benchmark) package=App; product=ThrushAppBench; name=Thrush; [[ "$platform" == mac ]] || { echo "$usage" >&2; exit 2; } ;;
    e2e) package=.; product=ThrushE2E; name=ThrushE2E ;;
    *) echo "$usage" >&2; exit 2 ;;
esac
case "$platform" in
    mac) sdk=macosx; minimum=27.0; triple="$(uname -m)-apple-macosx$minimum" ;;
    simulator)
        export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
        sdk=iphonesimulator
        # SwiftPM records the minimum as the app's SDK too, and the Duo's vertical status bar needs 27.1.
        minimum=27.2
        triple="$(uname -m)-apple-ios$minimum-simulator"
        ;;
    *) echo "$usage" >&2; exit 2 ;;
esac

# A package beside Thrush, as the sample is, sees Thrush only through its products, as any app does. The Release
# build rejects @testable. This rejects @_spi, an import of a module no product holds, and a file linked in from outside.
if [[ "$package" != . ]]; then
    targets=$(swift package dump-package)
    modules=$(jq -r '[.targets[].name] | join("|")' <<< "$targets")
    hidden=$(jq -r '[.products[].targets[]] as $public | [.targets[].name | select(IN($public[]) | not)] | join("|")' <<< "$targets")
    import="^[[:space:]]*(@[^[:space:]]+[[:space:]]+)*([a-z]+[[:space:]]+)?import[[:space:]]+([a-z]+[[:space:]]+)?"
    end="([.;[:space:]]|$)"
    if grep -rnE --include='*.swift' --exclude-dir=.build -e "$import($hidden)$end" -e "@(testable|_spi).*import.*($modules)$end" "$package" ||
        find "$package" -path "$package/.build" -prune -o -type l -print | grep .; then
        echo "$package reaches Thrush other than through its products." >&2
        exit 1
    fi
fi

out="$PWD/.build/$kind/$platform"
mkdir -p "$out"
stage=$(mktemp -d "$out/package.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Thrush.app"
sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
sdk_version=$(xcrun --sdk "$sdk" --show-sdk-version)
scratch="$out/swiftpm"
if [[ "$kind" == sample ]]; then scratch="$PWD/.build/sample/swiftpm/$sdk"; fi
# The benchmark builds beside the app, so the two share one build of the app's code.
if [[ "$kind" == benchmark ]]; then scratch="$PWD/.build/app/mac/swiftpm"; fi
build=(xcrun swift build -c release --package-path "$package" --scratch-path "$scratch" --sdk "$sdk_path" --triple "$triple"
       --product "$product")
"${build[@]}"
bin=$("${build[@]}" --show-bin-path)
if [[ "$platform" == mac ]]; then
    bundle="$app/Contents"
    executable="$bundle/MacOS"
    resources="$bundle/Resources"
else
    bundle="$app"
    executable="$app"
    resources="$app"
fi
mkdir -p "$executable" "$resources"
cp "$bin/$product" "$executable/$name"
if [[ -d "$package/Resources" ]]; then cp -R "$package/Resources/." "$resources/"; fi
if [[ "$platform" == mac ]]; then
    sips -s format icns docs/Thrush-app-icon.png --out "$resources/Thrush.icns" >/dev/null
    if [[ -d "$package/LaunchAgents" ]]; then mkdir -p "$bundle/Library" && cp -R "$package/LaunchAgents" "$bundle/Library/"; fi
else
    sips -z 180 180 docs/Thrush-app-icon.png --out "$resources/Icon60@3x.png" >/dev/null
    sips -z 120 120 docs/Thrush-app-icon.png --out "$resources/Icon60@2x.png" >/dev/null
fi

commit=$(git rev-parse HEAD 2>/dev/null || echo unknown)
dirty=false
if [[ -n "$(git status --porcelain 2>/dev/null)" ]]; then dirty=true; fi
toolchain=$(xcrun swift --version | head -1)
version=${THRUSH_VERSION:-$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || echo v0.1)}
python3 - "$bundle/Info.plist" "$package" "$kind" "$name" "$platform" "$commit" "$dirty" "$toolchain" "$sdk_version" "$minimum" \
    "${version#v}" <<'PY'
import plistlib
import sys
from pathlib import Path
path, package, kind, name, platform, commit, dirty, toolchain, sdk, minimum, version = sys.argv[1:]
info = dict(CFBundleDevelopmentRegion="en", CFBundleExecutable=name,
            CFBundleIdentifier="app.thrush." + kind, CFBundleName="Thrush", CFBundleDisplayName="Thrush",
            CFBundlePackageType="APPL", CFBundleShortVersionString=version, CFBundleVersion=version,
            CFBundleInfoDictionaryVersion="6.0", ThrushGitCommit=commit, ThrushWorktreeDirty=dirty == "true",
            ThrushToolchain=toolchain)
if platform == "mac":
    info.update(LSMinimumSystemVersion=minimum, NSHighResolutionCapable=True, NSPrincipalClass="NSApplication",
                CFBundleIconFile="Thrush", CFBundleSupportedPlatforms=["MacOSX"], DTSDKName="macosx"+sdk)
else:
    info.update(MinimumOSVersion=minimum, UIDeviceFamily=[1], LSRequiresIPhoneOS=True,
                CFBundleSupportedPlatforms=["iPhoneSimulator"], DTPlatformName="iphonesimulator",
                DTSDKName="iphonesimulator"+sdk, UILaunchScreen={},
                CFBundleIcons={"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["Icon60"]}},
                UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes": False},
                UISupportedInterfaceOrientations=["UIInterfaceOrientationPortrait",
                    "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"])
info["NSLocalNetworkUsageDescription"] = "Connect to the Thrush terminal server running on your Mac."
info["NSAppTransportSecurity"] = {"NSAllowsLocalNetworking": True}
own = Path(package) / "Info.plist"
if own.exists():
    info.update(plistlib.loads(own.read_bytes()))
with open(path, "wb") as f:
    plistlib.dump(info, f)
PY
if [[ -n "$(find "$app" \( -name '*.bundle' -o -name '*.metallib' \) -print -quit)" ]]; then
    echo "Unexpected package or shader resource in the app." >&2
    exit 1
fi
sign=(--force --sign "${CODESIGN_IDENTITY:--}")
if [[ -f "$package/Thrush.entitlements" ]]; then sign+=(--options runtime --timestamp --entitlements "$package/Thrush.entitlements"); fi
codesign "${sign[@]}" "$app" >/dev/null
# Code nested in a bundle must be signed before the bundle, and the deep check fails on any left unsigned.
codesign --verify --strict --deep "$app"
# Two builds of one app publish in turn, so neither moves its app into the other's.
lockf -k "$out/.lock" sh -c 'rm -rf "$1" && mv "$2" "$1"' sh "$out/Thrush.app" "$app"
echo "$out/Thrush.app"
