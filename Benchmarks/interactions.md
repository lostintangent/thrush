# Native input and echo latency

Build the Release app, then run the same input sequence through its native text responder and a fresh loopback socket.

```sh
scripts/build-app.sh proofs mac
bun Tests/ThrushProofs/peers/interaction-peer.ts .build/proofs/mac/Thrush.app .build/benchmarks/interactions.json

scripts/build-app.sh proofs simulator
bun Tests/ThrushProofs/peers/interaction-peer.ts --simulator "$udid" .build/proofs/simulator/Thrush.app .build/benchmarks/interactions-iphone.json
```

The peer expects 22 binary input frames. It checks one committed Japanese glyph after two marked-text updates, one bracketed paste and 20 printable keys. Each echo has a distinct terminal generation. The app also selects and copies a wide glyph across a soft wrap, reads a history row, and activates Latest.

Each key includes monotonic timestamps for the responder action, the WebSocket write and receipt of the corresponding echo. A matching Metal frame adds submission time. A drawable presentation callback adds visible-echo time on supported displays. The report publishes presentation percentiles only for runs in which all 20 keys have presentation timestamps. Compare visible echo against two display intervals using the interval measured on the same run. Environment fields record contention, thermal state, source revision and working-tree status.

The same report includes `anchoredReplay` for a scrolled 80 × 24 viewport with 1,000 history rows. Twenty replacements alternate between two pre-parsed snapshots whose numbered build steps shift by twelve rows. Each replacement must keep **Build step 512** at the top and **Build step 513** selected. The `milliseconds` samples and `p95Milliseconds` cover restoring the viewport and its native interaction state. Parsing, network latency and display timing are measured separately.

The [packaged Mac interaction report](interactions-mac.json) records a clean build of `ea88f0e` on the M1 Max with a one-minute load of 3.7 and an unlocked display. Across 20 keys, p95 was 0.285 ms to the WebSocket write and 2.058 ms to receipt of the matching echo. All 20 echoes reached Metal submission and the display. Visible echo took 32.727 ms p95, within two of the run's 16.667 ms display intervals, and receipt to presentation took 32.023 ms p95. Two further runs of the same build measured 31.498 and 47.129 ms visible-echo p95, so one run doesn't set a gate. Restoring the history reader and selection across 1,000 retained rows took 2.999 ms p95 over 20 replacements.
