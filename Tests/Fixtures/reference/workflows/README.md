# Recorded shell, Vim and Codex workflows

Each PTY read in the three recordings keeps its original byte boundary. Checkpoints carry the pinned xterm viewport, attributes, cursor, modes and scrollback. [ThrushCore's recording tests](../../../ThrushCoreTests/RecordingTests.swift) play the committed files offline, read by read, whole and a byte at a time. [Reference setup](../shell-and-vim/README.md)

The [live workflow tests](../../../../docs/testing.md#live-workflows) check the bytes the native view received against the reference with `live.mjs`, which reads the reference's screen and builds each expected checkpoint.

| Recording | Starting grid | Interactions and checkpoints |
| --- | --- | --- |
| `shell-workflow` | 80 × 24 | Resize to 45 × 18, type `./builx`, press Backspace, paste `d 126 130`, then press Enter. Bash 5.3.9 enables bracketed paste. The executed command compiles five numbered headers and returns to the shell. |
| `vim-resume` | 80 × 24 | Open `scratch.txt`, insert wide and combining text, resize through portrait and landscape, detach, resume on the same ID, save and quit. The recorded Vim session checks the saved file on disk. |
| `codex-session` | 80 × 16 | Launch Codex CLI 0.166.0 in a disposable workspace, enter a question about songbirds, watch the answer stream, press Ctrl-T, Page Up and Page Down, then enter `/quit`. |

## Shell selection

At `Copy soft-wrapped compiler path`, xterm selected from absolute buffer row 3, column 0 to row 4, column 39 (exclusive). The expected copy is the `copy.text` field, including the original combining accent. The intermediate soft wrap contributes no newline. `shell-selection.mjs` obtains this string through the pinned browser selection service. The recorded bytes include Bash enabling and disabling bracketed paste, the input delimiters and the PTY’s echo of the corrected command.

## Vim reattachment

`vim-resume.mjs` derives this recording from the real, saved-file-checked Vim recording. It adds a scripted detach and a server's serialized replay at the restored 80 × 24 size. A reference terminal stands in for the server's, which stays alive and never detaches. The resumed client starts with a new terminal at the same size and palette, applies the replay and then the rest of the live output.

| Boundary | Expected event |
| --- | --- |
| `Vim before detach` | Edited alternate screen with cursor at row 0, column 9 |
| `Vim detached` | Close the socket and retain ID `r5-vim` |
| `Vim resumed ready` | Receive the ready control with `resumed: true`. The fresh client grid is empty. |
| `Vim serialized replay` | Apply one 1,858-byte binary frame. Both buffers, cell colors and styles, modes and the cursor at row 0, column 9 match the uninterrupted session. |
| `Vim first live output after replay` | Apply Vim’s response to `:wq` after the replay |
| `Returned to shell` | Read the eight default-colored cells of the original `thrush$ ` prompt. The cursor follows the trailing space. |

The wide and iPhone replays are part of their recordings. A PTY server's scrollback serializer produced the wide one. Thrush's own serializer, the one `ThrushServer` sends a resuming client, produced the iPhone one, and [ThrushCore's replay tests](../../../ThrushCoreTests/TerminalReplayTests.swift) check that it restores every checkpoint of the iPhone recording. [Serializer](../../../../Sources/ThrushCore/Replay.swift) Through the reference, `vim-resume.mjs` checks that each replay restores Vim's exact screen and that the later live output lands as it does on the uninterrupted terminal. `--replay FILE` substitutes another server's serialized bytes.

## Codex transcript

`codex-session` records the Codex CLI answering one question. ThrushBench, CI and the end-to-end tests play its captured bytes and make no model request. [How it was recorded and sanitized, and its checkpoints](codex-readme.md)

Codex draws its interface in synchronized output. The terminal keeps parsing and answering queries, and the viewport holds what the view shows until the program ends the update or a second passes.

## fish clicks

`fish-click` records fish 4.2.1 at 40 × 8 in a PTY, with no greeting, suggestions or folder report. fish asks with `click_events=1` on its prompt's mark to hear clicks on its command line. After `echo one` runs, `echo world` is typed and a click on `world` sends the SGR press `ESC [<0;14;3M`, the cell the reference's screen shows it in. fish moves its cursor there, and `hello ` typed at the click runs `echo hello world`. [ThrushCore's viewport tests](../../../ThrushCoreTests/ViewportTests.swift) check that a click on that cell sends the same press, live and resumed.

## Reproduction

Regenerate the reference checkpoints from the committed source recordings. A single name selects one recording.

```sh
bun Tests/Fixtures/reference/generate.mjs
swift test --filter recordingPlaysBack
```

To record new shell bytes, run the first command with the captured Bash version, or the second with the captured fish version. The third rebuilds the Vim resume recording from the `vim-edit` capture and its recorded replay. Add `--check` to verify the checked-in recording instead.

```sh
python3 Tests/Fixtures/reference/workflows/shell-workflow.py --bash /opt/homebrew/bin/bash
python3 Tests/Fixtures/reference/workflows/fish-click.py --fish /opt/homebrew/bin/fish
bun Tests/Fixtures/reference/workflows/vim-resume.mjs
```

## Native pointer input

The Codex transcript pager enables X11 button, drag and all-motion tracking and requests SGR coordinates. The pointer recording exercises those modes through the reference's mouse service at 240 × 8, including legacy binary coordinates above ASCII, the 223-column limit, SGR release and wheel events, modifiers and the return to local selection. Its expected frames come from the reference terminal's binary and text streams. Regenerate from the repository root.

```sh
bun Tests/Fixtures/reference/generate.mjs pointer-input
```

## iPhone recordings

The phone recordings use real Vim, its server's serializer and the installed Codex CLI at the iPhone Duo's grids. The narrow Codex recording uses a localhost Responses endpoint that streams the wide recording's twelve-line answer into the CLI. The wide capture retains the original external provider response. Both recorded Codex sessions received white foreground and black background in their OSC 10 and 11 replies. [Handset recording procedure](phone/README.md)
