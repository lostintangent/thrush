#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
bun test Tests/Integration/peers/workflow.test.ts
swift build --product ThrushIntegration
bin=$(swift build --show-bin-path)
exec bun Tests/Integration/peers/workflow.ts "$bin/ThrushIntegration"
