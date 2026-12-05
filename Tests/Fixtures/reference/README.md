# Pinned reference

Thrush's fixtures, conformance cases and emulator comparisons come from one reference emulator: the exact `@xterm/headless`, `@xterm/addon-unicode11`, `@xterm/addon-unicode-graphemes` and `@xterm/xterm` packages in [package.json](package.json), locked by [bun.lock](bun.lock). [headless.mjs](headless.mjs) starts every reference terminal with the same options, 1,000 history rows, proposed APIs and Unicode 11 cell widths, or the graphemes addon's for a case about emoji sequences, and loads under Node or Bun. [reference.mjs](reference.mjs) adds what the browser package contributes under Bun: color and focus reports, the keyboard evaluator and the selection service. Each generated recording names the packages and options it came from.

Install the reference before regenerating anything. Swift builds and tests read the checked-in JSON directly and don't need it.

```sh
bun install --cwd Tests/Fixtures/reference --frozen-lockfile
```

## Unicode widths and PTY recordings

Run `bun Tests/Fixtures/reference/generate-widths.mjs` to regenerate the core's cell-width table. The generator queries the pinned Unicode 11 provider for each code point, then widens the emoji plane's scalars that Unicode 18 makes wide and marks the narrow emoji, regional indicators and skin tone modifiers, from Unicode 18 data files it checks against their SHA-256. Thrush looks up the table with its own Swift code.

Every recorder runs its program through one PTY session in [capture.py](capture.py), which records each read, key and window change in order. As the program runs, [replies.mjs](replies.mjs) answers its queries the way the reference does, so the recording follows the replies a terminal sends. [generate.mjs](generate.mjs) plays each capture through the reference and writes its recording to `Tests/Fixtures/recordings`, with the expected screen at every checkpoint. With no arguments it rebuilds every recording, and names such as `vim-edit` or `phone/vim-resume` select some.

The numbered compiler log and the interactive Vim session retain their actual PTY bytes and resize events. [Shell and Vim recordings](shell-and-vim/README.md)

Two further captures open the same Swift source in Vim against the dark and light themes. The PTY records Vim’s choice of background, the resulting syntax colors and the native repaints at four grid sizes. [Styled Swift recordings](styled-vim/README.md)

The three interactive workflow recordings include a soft-wrapped shell copy, an actual server-serialized Vim screen and a streamed Codex response. [Shell, Vim and Codex workflows](workflows/README.md)

## Conformance

The conformance harness runs every control function, these recordings, more real programs and seeded random streams through the reference and ThrushCore, and compares their complete state. [Conformance harness](conformance/README.md)
