# Conformance harness

The harness feeds the same bytes to the [pinned reference emulator](../README.md) and to ThrushCore. It compares everything a program can observe: cells and their attributes, wrap flags, history, the cursor, modes, the title and every reply, and the command marks a shell sets. It also compares the bells a program rings and the notifications it posts, which an app hears. It also checks what a person would see. After every write and resize, ThrushCore's screen is drawn the way the renderer draws it, which reuses a row's drawing until the row's generation changes. A cell that would show a stale drawing differs as `drawn[row][column]`. The Swift tests run the generated cases on every `swift test`, so CI fails when Thrush stops matching. CI also runs the harness against the reference and fails if any generated file would change.

```sh
scripts/sync-conformance.sh             # fail if any generated file would change
scripts/sync-conformance.sh --write     # regenerate the cases and lists
```

The script installs the reference from its lockfile, builds ConformanceRunner in release and runs the harness, then the [replay check](#replays). `swift test` runs the Swift conformance tests.

## Corpora

- **Functions** ([functions.mjs](functions.mjs)) have one case per control function, parameter form and edge. Each case draws a canvas of text, wide characters and colors, runs a setup, applies the subject, takes a checkpoint and prints a marker, so the next write shows where the subject left the cursor and rendition. Focus reporting cases also move the terminal's focus between writes. The harness asserts that function cases reach every handler the reference registers.
- **Programs** ([programs.mjs](programs.mjs)) are real PTY recordings: the shell, Vim, Codex and Clang fixtures in `shell-and-vim`, `styled-vim` and `workflows`, and the scenarios in [programs/](programs/) covering zsh, Bash, both marking their commands with OSC 133, a pager, git, editors, process monitors, tmux and screen, Python, lazygit, ripgrep's links with Vim's spelling underlines, Neovim and Helix with sourcekit-lsp, fzf, btop, Claude Code, Claude Code with emoji typed and answered, and Copilot CLI. Each plays read by read with every resize.
- **Streams** ([streams.mjs](streams.mjs)) are 400 seeded random mixes of text and control functions, written in chunks split inside UTF-8 scalars and escape sequences, and 100 more that mix in flags, skin tones, families and keycaps.

Thrush prints an [emoji sequence](../../../../docs/emulator.md#widths-and-clusters) as one character, as the reference does with its graphemes addon. So the cases that print emoji sequences, the `print` cases about them, the last 100 streams and `claude-emoji`, name the addon and play on a reference that loads it. The addon's tables are Unicode 15's, so no case prints an emoji newer than that. Every other case plays on Unicode 11 widths, and its emoji sequences are ones that don't join.

[capture-programs.py](capture-programs.py) records the scenarios in disposable PTYs with an `xterm-256color` environment. [replies.mjs](../replies.mjs) answers the programs' queries as the reference would, so each recording follows the replies a terminal sends. Re-record with `python3 Tests/Fixtures/reference/conformance/capture-programs.py [--only NAME]`, then regenerate.

The reference parses OSC 133 and keeps nothing, so [xterm.mjs](xterm.mjs) keeps each command mark on the reference's own line object, which carries it wherever the reference moves that line, through scrolling, a resize and history. A line erased whole by ED, or reused for a new one, loses its mark. The rules are [the emulator design's](../../../../docs/emulator.md#the-screen), apart from the fresh line Thrush starts before a prompt, which the known gaps list with its reason.

## What the harness writes

- `Tests/ThrushConformanceTests/Cases/{functions,programs,streams}.json` holds every case with the reference's checkpoints. Cells and lines are interned, so long histories stay small.
- `Tests/ThrushConformanceTests/KnownGaps.json` lists the cases Thrush doesn't match yet, by the function they exercise. The tests expect each listed case to fail. A case that starts matching fails as an unrecorded known issue, so the list only shrinks. After a fix, regenerate with `--write` and commit the shorter list. A gap Thrush keeps by choice has a reason written by hand, which the harness keeps when it regenerates.
- `Tests/ThrushConformanceTests/ReferenceDefects.json` lists the cases where the reference is wrong, such as a crash, a dropped character, corrupted history or state Thrush's replay can't rebuild. Each entry has a reason written by hand and the exact differences, which the harness regenerates. Thrush must differ in exactly those ways, so a change on either side shows up in review. Any case where the reference throws must be listed.

The `zsh-clear` program seeds 38 numbered lines on an 80 × 24 terminal before each invocation. macOS `/usr/bin/clear` sends ED 3, CUP, ED 2. Homebrew ncurses `clear` sends CUP, ED 2, ED 3. In the recording both programs finish their erase in a separate PTY read before zsh draws `thrush$ `. To capture a new session on a Mac with both commands, run `python3 Tests/Fixtures/reference/conformance/capture-programs.py --only zsh-clear`. It uses the reference installed from `Tests/Fixtures/reference/bun.lock`.

The `neovim` and `helix` programs need `nvim` or `hx` on the PATH and Xcode's `sourcekit-lsp`, which reports two errors in a small Swift file. `fzf` and `btop` need those commands. The `claude`, `claude-emoji` and `copilot` programs need Claude Code or Copilot CLI on the PATH and no account: the recorder serves a scripted model on a local port, which reads a note, edits it and answers in Markdown, so the agents run their real permission, diff and Markdown views without a network or cost.

The `decorations` program needs ripgrep's `rg` on the PATH. rg links each match to its file's real path and host, so the scenario searches a project at `/tmp/thrush-decorations` and reports the host as `thrush`, which keeps the links the same on every Mac. Vim leaves underline styles and colors off for `xterm-256color`, so the scenario turns them on the way configurations do, first with 256 colors and then with true color.

## Replays

A client that falls behind or reconnects gets ThrushCore's [replay](../../../../docs/protocol.md#replay) in place of the output it missed, so a replay has to rebuild everything the live terminal holds. [replays.mjs](replays.mjs) checks that for every recorded program, function case and stream. ThrushCore takes its replay after every write and resize, and a terminal resumes from it in ThrushCore and in the reference. Each is held to the live ThrushCore terminal right after the replay, after every later step and at the end. Right after the replay and at the end, the comparison includes history and the normal screen behind the alternate one.

- **ThrushCore** resumed from a replay has to match the live ThrushCore terminal exactly, everywhere.
- **The reference** resumed from a replay has to show what the live ThrushCore terminal shows, since that's the screen the replay carries and what a browser client resumes to. It's compared place by place: each field, each row's wrap, mark and cell, and each reply. Six rules leave a place out, and each rests on an entry the live comparison already keeps:
  - **The live reference differs there too.** Every case where the live reference differs from Thrush is in `KnownGaps.json` or `ReferenceDefects.json` with its reason, so a resumed reference that differs at the same place shows that difference in another form. A place where the resumed reference matches the live reference passes too, since its difference from Thrush is already listed.
  - **The replay carried Thrush's value there.** Where the live reference differed from Thrush when the replay was taken, the replay gives the resumed reference Thrush's value, which the live reference never held. Thrush can change that place later where the reference leaves it alone, so the resumed reference keeps it while both live terminals move on. Erasing a row ends the next row's join in Thrush and not in the reference, as the `zsh program` entry in `ReferenceDefects.json` records. A place where the resumed reference still shows the value the replay carried passes, until either reference shows something else there.
  - **The case is a known gap.** Thrush declines a known gap's function on purpose, such as DECIC and DECDC, so a resumed reference that performs it has nothing of Thrush's to match.
  - **The reference gives a character another width.** A replay prints each row's text and leaves each character's width to the terminal it resumes, so a reference that measures a character differently lays out the rest of the row elsewhere. The `print · emoji newer than Unicode 11` entry in `ReferenceDefects.json` records the one such case, emoji newer than the reference's width table.
  - **The reference rewraps around another cursor.** The reference moves the cursor off its line when lines below it rewrap, and rewraps the cursor's line, which Thrush cuts at the new width for the program to redraw. A reference resumed with Thrush's screen starts a later resize from the cursor Thrush kept, so it corrupts other rows than the live reference does. The `resize · narrower with a soft wrap` entry in `ReferenceDefects.json` records it, and `resize · narrower with wide text` resizes the same way.
  - **The cell is empty.** An empty cell holds no link, since it has no text to show one. Thrush redraws an empty cell by erasing it, and like an erased cell it holds no link, as the last sentence of the `OSC 8 · across a wrap` entry in `ReferenceDefects.json` records.

A checkpoint can't show everything a replay carries, such as the saved cursor, tab stops, character sets, keyboard flags or the colors a program set. So a probe asks for that state or prints what reveals it, on the screen the program is on and then on each screen, in parts that each end with a visible checkpoint. ThrushCore is probed on a copy of each terminal right after the replay and at the end. The reference can't be copied, so it's probed only at the end. The only reply a replay may produce is the focus report that turning on mode 1004 sends, which tells the program whether the resumed client has focus. A replay never rings the bell or posts a notification.

The check fails on any difference and lists each one with where it first appears. It spreads the cases across a worker per core, each with its own ConformanceRunner, and the report comes out the same however many workers run.

```sh
bun Tests/Fixtures/reference/conformance/replays.mjs --thrush .build/release/ConformanceRunner
```
