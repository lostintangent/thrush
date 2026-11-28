#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build --product ThrushIntegration
bin=$(swift build --show-bin-path)
bun Tests/Integration/peers/first-bytes.ts "$bin/ThrushIntegration"
exec bun Tests/Integration/peers/lifecycle.ts "$bin/ThrushIntegration"
