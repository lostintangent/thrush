#!/bin/bash
# Builds the sample, a separate package that depends only on the public Thrush product, for Mac, iPhone Simulator and
# iPhone. Each build has its own scratch path, so the three build side by side.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
scripts/build-app.sh sample mac & mac=$!
scripts/build-app.sh sample simulator & simulator=$!
# An app for a physical iPhone needs a provisioning profile, so that build stops at linking.
xcrun swift build -c release --package-path examples/swiftui --scratch-path .build/sample/swiftpm/iphoneos \
    --sdk "$(xcrun --sdk iphoneos --show-sdk-path)" --triple arm64-apple-ios27.2 --product Sample & iphone=$!
failed=0
for build in $mac $simulator $iphone; do wait $build || failed=1; done
exit $failed
