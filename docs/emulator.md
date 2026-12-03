# Emulator design

A shell writes bytes. Every byte is either text or part of a control function. Text prints at the cursor. A control function is performed by name.

```
bytes ─▶ parser ─┬─ text ─────────────▶ print
                 └─ control function ─▶ perform
```

That is the whole read path. `Terminal.write` is a loop that asks the parser for the next piece and either prints it or performs it. The parser knows the grammar of bytes and nothing about what any function means. `perform` switches on a function's family, and each family's `switch` has a case for every function Thrush supports, written as operations on the screen or as a change to the terminal's state.

SGR is the one function `write` names itself. It never touches the screen. It only changes the pen the next text prints with, so `write` reads as three cases: text prints with the pen, SGR changes the pen, and everything else is performed.

The parser holds the arguments of the token it just returned, and `print` and `perform` read them only through its `parameters`, `payload` and `glyphs`. Text keeps running until a function is performed, and `REP` and combining marks depend on that. A combining mark joins the character before the cursor, and over a blank it's dropped. A mark meets a blank only after a wide character is dropped because it doesn't fit at the last column with autowrap off. A resize keeps the run only where printing could have left it, with a character in the pen and character set ending at the cursor, so a replay can always print its way back into the run.

Some functions are questions, such as where the cursor is. `perform` adds its answer to the reply that `write` returns. Input runs the other way through `encode`, which turns a key, a paste or a click into the bytes the program expects, reading the modes its output set.

ThrushCore is fast because a few techniques hide behind these names. Text is found 16 bytes at a time inside the parser, the parser's state machine is a table, printing stores a run of cells at a time, and rows are recycled through rings instead of allocated. None of them appears in `write` or `perform`, so the code that says what a terminal does reads the same as this paragraph. [Where the speed lives](#where-the-speed-lives) names each technique and what it saves.

The workflows Thrush serves define what each byte should do, and the conformance harness checks it against an independent witness. It feeds the same bytes to a pinned reference emulator and to Thrush, and every case where they differ is listed with the reason. The rest of this document records the shape that keeps the core fast, correct, easy to read and easy to extend.

## Principles

- **Fast.** The core must outrun the fastest emulator cores we can measure, on the same machine and doing the same work. The [comparison benchmark](../Benchmarks/comparison.md) holds that bar. ThrushBench fails any change that misses its budgets, and a change to the core runs it and the comparison before and after on the same machine.
- **Simple.** The simplest, clearest design is the goal, and speed comes from choosing the right structure rather than clever code. Each file holds one idea and opens by saying what it does and why. Names say what things mean, there is one way to do each thing, and nothing exists for a case we don't have. The few low-level techniques live in small files that explain themselves and the measurement behind them, so everything else reads plainly. Code this plain is also code people can learn from. Someone new to terminals can read ThrushCore from bytes to cells and understand how an emulator works.
- **Workflows settle behavior, Swift settles structure.** Thrush matches the reference wherever a program's meaning is at stake, and the harness lists every case where it differs, with the reference's result, Thrush's result and why. A reference defect is a case where the reference is wrong, such as a crash, a dropped character, corrupted history or state a replay can't rebuild. The terminal keeps nothing its own replay can't restore, so a client that attaches later sees what a live one sees, and where the reference keeps more, Thrush lets it go. A known gap kept by choice is a behavior no workflow needs, such as X10 mouse reports. The rest are the rules below for the app's theme, pasteboard and keyboard. The reference is a witness, not a design to copy, so the code never names it. How the code gets there is ours, written as idiomatic Swift rather than ported classes, callbacks or handler registries. Comments explain behavior directly instead of pointing at another project.
- **An app's theme change never undoes the program.** Colors a program sets with OSC 4, 10, 11 and 12 last until it restores them with OSC 104, 110, 111 or 112, and the app's theme fills in the rest. The reference discards them when its theme changes. The program's output never carries that change, so the server that repaints a resumed session can't see it either. Keeping the program's colors means a theme change and the next resume show the same colors.
- **A program can follow the app between dark and light.** Mode 2031 and DECDSR 996 come from Contour's [color palette update notifications](https://github.com/contour-terminal/contour/blob/master/docs/vt-extensions/color-palette-update-notifications.md), which the reference doesn't implement. A program that sets mode 2031 hears `CSI ? 997 ; 1 n` when the app's theme turns dark and `CSI ? 997 ; 2 n` when it turns light. DECDSR 996 asks for the current appearance with the same reply. The theme's background decides, and it's dark when white text contrasts with it more than black does. Colors the program set never count, so a program hears only what the app changed. Where the spec is silent, Thrush does what [Ghostty](https://github.com/ghostty-org/ghostty/blob/69023b81/src/terminal/Terminal.zig) does. Setting the mode sends nothing, DECRQM reports it, DECSTR keeps it and RIS clears it. Until the app supplies a theme, DECDSR 996 goes unanswered, so a headless terminal stays silent.
- **A program can copy to the device's pasteboard.** OSC 52 copies text, so a yank in Neovim, Helix or tmux reaches the device in a person's hands, even when the shell runs on another machine. Apple platforms have one pasteboard, so every selection a program names copies to it. A read with `?` goes unanswered, so a program can't see what a person copied elsewhere, and an empty or malformed copy changes nothing. The control-string limit caps a copy near 7.5 MB of text. Of the capabilities XTGETTCAP asks about, Thrush reports only Ms, the one that says how to copy, so a program that asks first, as Neovim does, learns it may. Every other name goes unanswered, as Ghostty does, so a reply never carries a program's text back to the shell. The reference implements neither, so the harness lists Thrush's replies as reference defects.
- **A program can tell Shift-Enter from Enter.** Legacy key encoding sends Enter and Shift-Enter as the same carriage return, so a program like Claude Code or Codex can't start a new line without sending the prompt. Both ask for the [kitty keyboard protocol](https://sw.kovidgoyal.net/kitty/keyboard-protocol/), which the reference doesn't implement. Thrush supports its flags 1 and 4. Flag 1 reports Escape and every chord legacy encoding can't tell apart as `CSI code ; modifiers u`, so Shift-Enter sends `CSI 13 ; 2 u`. Flag 4 adds the shifted key to a chord, so Control-Shift-A sends `CSI 97 : 65 ; 6 u`. Text keeps its usual bytes, and so do keys legacy encoding already tells apart, except that the cursor keys ignore application mode. Each screen keeps its own stack of up to eight pushes, each with the flags the program asked for, so a replay hands all of them to a client that supports more. `CSI ? u` reports the top entry's flags that Thrush supports, so a program asking for more learns what it got. DECSTR and RIS empty both stacks, as kitty does, so a program that resets the terminal as it exits leaves keys reported the usual way. The harness lists Thrush's replies as reference defects.
- **The dispatch reads like the spec.** Every supported control function appears once, by name, in its family's `switch` under `perform`, or as SGR's one case in `write`. Anything absent there is unsupported, and the harness says so.
- **State, not events.** `Terminal` is a `Sendable` value. The session and view read what they need, such as the title, modes or text to copy, after applying output. Nothing in the core calls back into them.
- **Fast by construction, safe by default.** Design starts from the hot path, and every change is measured. Use safe Swift such as `Span`, `MutableSpan` and `InlineArray`. The one exception is `Array.rotate` in [Rotation.swift](../Sources/ThrushCore/Screen/Rotation.swift), which moves elements in blocks because safe Swift moves them one at a time.

## Layers

ThrushCore's folders follow its layers. [Terminal.swift](../Sources/ThrushCore/Terminal.swift) is the place to start.

| Layer | Lives in | Knows | Doesn't know |
| --- | --- | --- | --- |
| `TextScanner` | [Parser/](../Sources/ThrushCore/Parser) | Where text ends. It finds printable ASCII runs, decodes other text into scalars that carry their widths, carries a split scalar across chunk boundaries and discards malformed bytes, so an interrupted prefix such as `E2 82` before `Z` leaves only `Z`. | What any control does. |
| `Parser` | [Parser/](../Sources/ThrushCore/Parser) | Where text ends and where a control function starts and ends, across reads that split either anywhere. It reads text through `TextScanner`, names each complete function, keeps the parameter bytes as they arrive and keeps the payload of a string Thrush performs, up to its size limit. | What any function does. Adding a function names it in [ControlFunctions.swift](../Sources/ThrushCore/Functions/ControlFunctions.swift) and never changes the parser. |
| `Terminal` | [Terminal.swift](../Sources/ThrushCore/Terminal.swift), with the functions in [Functions/](../Sources/ThrushCore/Functions) | `write` prints text, gives SGR to the pen and hands every other function to `perform`, which knows each function's parameter defaults and writes it in the screen's operations. LF is an index and then a new line, and IL scrolls the rows from the cursor down. | How the grid stores cells. |
| `Screen` | [Screen/](../Sources/ThrushCore/Screen) | Cursor, margins, cells, wraps, history and both buffers. Functions change the cells and cursor through five operations: `print`, `move`, `scroll`, `shift` and `erase`. Only `resize`, `setAlternate` and `reset` rebuild the grid as a whole. The rest is state the functions set and read, such as whether a row starts a new line. | Escape sequences, or which function a change came from. |
| `ReplayWriter` | [Replay.swift](../Sources/ThrushCore/Replay.swift), beside Terminal.swift | The bytes a program would write to bring a blank terminal of the same size to this one's state: both screens and their history, the modes, keyboard flags, colors and title. It ends with the control or scalar a read left unfinished, which the parser and scanner keep, so the next live byte completes it. | How the state came about. |
| `Terminal.Input` | [Input/](../Sources/ThrushCore/Input) | `encode` turns a key, a paste or a click into the bytes the program expects, reading the modes and keyboard flags its output set. | Which native event a key came from. |

[Viewport/](../Sources/ThrushCore/Viewport) sits beside these layers and only reads them, as [From cells to a picture](#from-cells-to-a-picture) explains.

`Terminal.CharacterSet` translates printable ASCII using the mapping the program selected, such as ASCII or DEC line drawing. `Terminal.CharacterSets` holds the four slots G0 through G3 and tracks which mapping is active.

Input keeps one key table that maps each `Terminal.Input.Key` to its sequence, with a single shared modifier rule. Option is Meta on a character key, sending Escape before the chord without it, so Option-B sends `ESC b`. Text that Option composes, as the Mac keyboard does by default, arrives as text instead.

## Following one chunk

A shell that prints a green prompt sends these 17 bytes.

```
ESC [ 3 2 m ~ / s r c ESC [ 0 m ␠ $ ␠
```

Here is how ThrushCore turns them into cells.

1. **The chunk arrives.** The session calls `Terminal.write(_:)` with a `Span` over the bytes, and `write` asks the parser for the next piece. The first byte is ESC, which starts a sequence.
2. **The parser enters a control sequence.** ESC followed by `[` introduces CSI, the control sequence introducer. The parser forgets the previous header. A chunk can end right after ESC, after `[`, or between digits. In each case the parser keeps what it needs for the next read.
3. **The parser finds the final byte.** It scans past the digits `3` and `2` to `m` and names the function, `.csi(.graphicRendition)`. The whole header is in this chunk, so the parser lends the range that holds `32` instead of copying it. If the read had ended between the digits, `Parameters` would keep the first digit and append the rest on the next read, so a split header reads exactly like a whole one.
4. **The pen changes.** SGR is `write`'s one named case. `pen.applySGR` reads 32 from the chunk and selects palette color 2, green. The change affects only future cells, so the frame generation stays the same. Any other function, such as cursor position, copies its header into `Parameters` and goes to `perform`.
5. **Text takes the fast path.** The parser is back in the ground state and `~` is printable, so it reads a run. `TextScanner.endOfASCII` finds where the run stops, at the next ESC, checking a long run 16 bytes at a time. The parser returns the run as a range of the chunk, and `print` hands those five bytes to `Screen.print` as one `Span`. It wraps at the right margin if needed, then `Row.writeASCII` stores each byte as a cell with the green style. The cursor advances five columns and the generation goes up by one, so the renderer knows to draw.
6. **The rest repeats the pattern.** `ESC [ 0 m` resets the pen the same way, and ` $ ` is one more run in the default style.

When a program asks a question, the answer comes back from the same call. If the chunk ended with `ESC [ 6 n`, a cursor position request, `perform` would append `ESC [ 1 ; 9 R` to the reply, which `write` returns for the session to send to the shell.

Keys flow the other way. Pressing Up calls `Terminal.encode(.key(.up))`. The key table maps Up to cursor final `A`, so it sends `ESC [ A`. If the program enabled application cursor keys with `ESC [ ? 1 h`, it sends `ESC O A` instead. Enter sends a carriage return, and so does Shift-Enter until the program pushes keyboard flags with `ESC [ > 1 u`, after which Shift-Enter sends `ESC [ 1 3 ; 2 u`.

Scrolling reaches a program that takes it, which is one that reports the mouse or draws the alternate screen. The view sends one wheel press per row of travel, and `encode` turns each into a wheel report. On the alternate screen without reporting it becomes Up or Down through the same key table, without modifiers or position, as in the reference. The reference sends one arrow per wheel event, and Thrush sends one per row so a long swipe moves as far as it would through history.

## From cells to a picture

The grid is the program's state, and only the program's output changes it. A person reads it through a viewport, a window onto the grid and its history that the reader moves and the program never sees. [Viewport/](../Sources/ThrushCore/Viewport) is the layout and hit testing behind every renderer. It lays out what shows: which rows, where each cell falls in device pixels and what each row draws. It hit-tests points against that layout, so a pointer finds a cell or a link and becomes a selection, a link to open or a report for a program that tracks the pointer. It also keeps the reader's state: where they've scrolled, what they've selected and the press in progress. A renderer only turns the layout into pixels, and its host turns the platform's events into the viewport's calls and measures the font. Because all of it lives in the core, every platform scrolls, selects, opens links and draws the same way.

- `Viewport` decides which rows show: history above the screen, the inset that covers the canvas's bottom, and the position a scroll moves. At the latest the view follows new output, and away from it a reader's place holds, even through a resize or a replay that rebuilds every row. [Scrolling](design/scrolling.md) explains the model.
- `Selection` is two cells counted from the oldest row in history, so it stays on its text as history grows and drops its oldest rows. The snapshot reads the text under it, and the word or line a double or triple click selects.
- [Viewport+Pointer.swift](../Sources/ThrushCore/Viewport/Viewport+Pointer.swift) decides what a pointer does at a point on the canvas. A program that tracks the pointer hears its presses, drags and releases while its screen shows, and once it hears a press it hears that button's release, so no button stays down. Otherwise a press selects by character, word or line, a press with the platform's link modifier holds a link until it opens, and a secondary press asks for the menu. A drag stays on its text as output moves it and ends when the grid changes size. A screen switch or a reset ends it too, with the selection and the engaged link, since the content they were in is gone. The platform turns its events into these calls and does what each returns.
- `LinkFinder` finds the `http` and `https` URLs a program prints as plain text, so they open like the links programs send with OSC 8. A link's destination comes from its URI alone, read as a browser reads it: a web page, an app, a file path to copy, or inert when a browser and the platform could read it as different places. A Unicode or IPv6 host passes through as written. The platform's own URL parser has the last word, and opens a link only when it reads the scheme and host the core read, label for label or as the same IPv6 address. A found URL it won't open isn't a link at all, since there's no program's link to copy. A menu shows the host that parser read, so a Unicode name shows as the punycode that opens. Past ASCII, a URL runs through letters, marks and digits of any script and ends at anything else, from a table `scripts/generate-link-kinds.swift` writes from Unicode's general categories. The selection's words spell out White_Space as ranges, so the Wasm module links no Unicode property tables for either.
- [Snapshot+Lines.swift](../Sources/ThrushCore/Viewport/Snapshot+Lines.swift) says which rows make up a logical line across soft wraps, which all three read.
- `TerminalTheme` holds an app's colors, and `Paint` resolves them with the program's into one table: the 256 indexed colors, then the foreground, background, cursor, cursor ink, selection and selection ink. Cells hold positions in that table, so a theme change recolors every row without rebuilding one. Contrast follows WCAG, from a table of linear sRGB values because the standard library has no `pow`.
- `GridMetrics` turns the numbers a renderer measures from its font into whole-pixel column edges, rows, a baseline and the lines drawn with text, and says which grid fits a canvas.
- `RowBuilder` decides what each row draws. It turns the rows that show into a `Drawing` of quads for backgrounds, glyphs and lines, numbers each glyph a renderer must rasterize, and sends a row's quads only when nothing drawn before matches them. The viewport keeps one and draws through it, handing it the rows that show with the selection, the URLs found there that the platform opens and the link a reader engages, so a renderer draws what the viewport decides without reading its rules. `BoxDrawing` gives the fills and strokes for the characters programs build boxes and bars from. [Rendering](rendering.md#row-buffers) explains both.
- Time is a number the platform passes in, so the core reads no clock. `TextBlink` fades blinking text and `CursorBlink` switches a cursor that takes typing, and `RowBuilder` draws both at the time a frame shows and says in `nextDraw` when the picture next changes on its own. `SynchronizedOutputGate` holds a program's synchronized output until it ends or a second passes, and says when that second is up. [When a frame draws](rendering.md#when-a-frame-draws) explains how a view follows them.

The viewport reads the emulator only through a `Terminal.Snapshot`, and nothing in the emulator reads the viewport. Someone reading ThrushCore from bytes to cells never meets it. Its lengths are device pixels the platform measures, and the platform's renderer rasterizes glyphs and draws the quads it's given.

## Where the speed lives

Each technique sits behind one name in one place, and none is spelled in `write`, `print` or `perform`. The cost of each is how many more instructions per pass the [comparison workloads](../Benchmarks/comparison.md) took at 80 × 24 with that technique alone removed. The unsafe rotation is measured in cycles against its best safe form instead, since safe swaps save instructions and then stall.

**Text**

| Technique | Lives behind | Removing it costs |
| --- | --- | --- |
| Printable ASCII is found 16 bytes at a time | `TextScanner.endOfASCII`, called by `Parser.next` | ascii +48%, scroll +11%, vim +10% |
| Other text decodes into a run of up to 64 glyphs that carry their widths | `TextScanner.decodeText`, called by `Parser.next` | wide +214%, shell +24% |
| Each character is decoded from one four-byte read, branching on the lead byte | inside `decodeText` | wide +23.5% |
| ASCII shorter than a 16-byte block joins a glyph run in one widening store, and a longer stretch ends the run | inside `decodeText` | shell +5.1%, wide +2.7% |
| A run of ASCII is stored as cells in one pass, with autowrap on, insert mode off and the ASCII character set active | `Screen.print` for a span of bytes | ascii +2396%, scroll +622%, vim +609% |
| A run of glyphs at or past a row's last used cell is stored in one loop, leaving overwrites, combining marks and wraps to the one-character writer | `Screen.print` for a span of glyphs | wide +157%, shell +134% |
| ASCII written past a row's last used cell takes its own branch | inside `Row` | sgr +4.4% |
| Widths come from two table lookups, a scalar's 256-scalar page and then its two-bit width. Pages repeat across the code space, so the Unicode 11 table's 4,352 page indices and 99 distinct pages take 10,688 bytes | `ColumnWidth.of` | It's the width table itself |

**Control functions**

| Technique | Lives behind | Removing it costs |
| --- | --- | --- |
| Text and lone C0 controls never enter the state machine | the ground path of `Parser.next` | scroll +33%, region +19%, ascii +15% |
| One table load per state and byte | `Parser.transition(from:scalar:)` | It's the state machine itself. Holding the table in each parser, instead of reading a lazy static through `swift_once` on every lookup, is worth codex +7.3% |
| A control sequence that arrived whole is read in one pass, and one in pieces or with a private marker walks the table in `Parser.readSequence` | `Parser.readWholeSequence` | sgr +55%, codex +43%, cursor +40%, vim +28% |
| A whole SGR is lent from the chunk, not copied | `Parameters.lend`, read only by `write`'s SGR case | sgr +4.3% |
| A whole sequence's parameter bytes are found as one run, by a scan kept out of line | `Parser.endOfParameters`, used by `readWholeSequence` | sgr +3.8%, cursor +2.1%, codex +2.1% if inlined |
| String payloads are read as runs | the string states in `Parser.readSequence` | codex +22.8% |
| SGR applies its operands as it reads them, in order | `Style.applySGR`, one reader kept out of line | sgr +41%, codex +21.5%, vim +17%, sgr +8% if inlined |
| Each family's functions are performed by their own small function | `perform`'s family switch | scroll +10.3%, region +6.1%, ascii +5.1% |
| C0's `perform` stays small enough to inline into `write`, with tabs and backspace kept out of line | `Terminal.tab` and `Terminal.backspace` | scroll +8.9%, region +3.4%, ascii +2% in cycles if tabs inline, scroll +1.4% if backspace does |
| DCS's `perform` also inlines into `write`, with its DECRQSS answer built out of line | `Terminal.Reply.statusString` | sgr +2.9% to +4.7% in cycles if inlined |
| Every cut through a wide glyph is checked inline, with the repair kept out of line | `Row.clearWideGlyph` | sgr, vim and shell +3% to +4% in cycles if the check goes out of line with it |
| Hot helpers are always inlined | `TextScanner`, `Parser`, `Parameters` and `GraphicsRendition` | wide +39.5%, cursor +29%, sgr +20.8%, codex +10.9% |

**Storage**, described in the next section

| Technique | Lives behind | Removing it costs |
| --- | --- | --- |
| History is a ring | `History` | scroll +2047%, ascii +1729% |
| Rows are recycled, never allocated | `History.append` and `Screen` | scroll +170%, ascii +144% |
| A full history's swap inlines into every scroll, and filling it stays out of line | `History.append` | scroll +6.1%, ascii +6% in cycles |
| The visible rows are a ring | `Screen`'s buffers | scroll +91%, ascii +80% |
| Scroll regions rotate in place, as do the cells after an inserted or deleted character | `Array.rotate` in Rotation.swift | region +2696% |
| A rotation moves its elements in three block moves, without retaining or releasing them | inside `Array.rotate` | region +8% in cycles with a ring of slot indices, +42% with swaps. A stream of character insertions and deletions +42% with a loop of single cells, though no comparison workload edits a line |
| Clearing a row resets its length instead of blanking its cells | `Row.clear` | ascii +12.6%, scroll +12.3% |
| Rarely taken row paths are kept out of line | `Row` | scroll +1.8% to +9.2% across code layouts |
| A row is padded to 64 bytes, a power of two, so scrolling a region and filling history move whole rows faster | `Row` | region +1.6%, scroll +1.8%, ascii +1.1%, and region +4% in cycles |

## Storage

Storage is shaped so that printing writes each cell once, scrolling moves no cells and steady output allocates nothing, while a renderer keeps reading the frame it was handed.

- **A row reserves its width once.** A row stores the cells it has written and a length that counts the ones in use. The columns from the length on are blank in the default style, so a new blank row holds nothing. The first write reserves the full width. Text past the stored cells is appended rather than filled with blanks and then overwritten, so a growing row never reallocates.
- **Clearing a row resets its length.** The cleared row keeps its cells, and the next write overwrites them in place. A write that starts past the length blanks only the gap before it, so cells past the length are never read and never need clearing.
- **A cell is 8 bytes of plain data.** `StoredCell` holds the glyph, a scalar in 21 bits with the width flags above it, and `stylePosition`, which selects a style from the row. A blank cell in the default style is all zero bits, so blanking cells is a memset and printing a run stores one word per cell. A glyph with combining marks keeps its string in the row's cluster table, keyed by column. Clearing the row empties the table but keeps its storage, so the next mark on a recycled row doesn't allocate a table.
- **A row stores each style once.** The row keeps a short list of the styles its cells use, and each cell holds a position in that list. Printing finds the pen once per run. The default style needs no entry, and a run in the style added last reuses that entry. Any other style is appended, even if an older entry matches. The list travels with its row, so a row in history or in a snapshot can be read on its own, and nothing tracks when a style falls out of use. Clearing the row empties its list, and a list that fills twice the row's width is compacted to the styles still in use. A style is two 64-bit words. The first packs both colors, eight flags and the underline style, and the second holds the underline color and a link number. The default style is zero in both, so comparing two styles is two compares, and the style grew without making cells bigger. Output that changes style on every cell pays for the list, since each of those cells appends an entry. That takes about 6% of the SGR workload's time.
- **A link is a number in the style.** OSC 8 opens a link, and the screen's link table gives it a number that the pen carries until OSC 8 closes it. SGR 0 and restoring the cursor leave the open link alone, and erased cells hold no link. A link with an id keeps one number, so text a program redraws or splits across rows stays one link. A link without an id gets a new number each time it opens. The table frees a number once no cell on either screen or in history holds it and the pen doesn't, and checks only after opening as many new links as it kept the last time, so the cost per link stays small. A table that holds 65,536 links or 4 MiB of their text checks every 64 opens instead, so it takes new links as soon as the old ones are gone. A target longer than 2,083 bytes or an id longer than 250 opens no link, the lengths VTE and iTerm2 accept. A snapshot holds only the table's entries, and `snapshot.link(for: style)` returns a cell's link.
- **A line feed recycles a row.** Once history is full, `History.append` hands back the row it evicts, and the scroll clears it in place as the new bottom row. It keeps its reserved width, so scrolling at full speed allocates nothing. Erasing the display clears whole rows in place the same way.
- **A scroll region rotates.** Scrolling inside a region rotates the row slots between its margins, and the row that leaves becomes the new blank row, cleared in place. No row is copied, retained or released. Index, reverse index, inserting and deleting lines and scrolling up and down share the same rotation.
- **The screen and history are rings.** The visible rows rotate through a circular index, so a full-height scroll moves one index. History is a ring of up to 1,000 rows that keeps its oldest row at index zero. When a new shell replaces an expired one, the session moves the previous shell's normal screen into the same ring. The first live row starts blank. An absolute index marks where previous shells end, so eviction advances through older and newer output in order. A reconnect reconstructs only the current shell from the server's replay. A resize reflows the previous shells' rows at the new width and keeps them above the live screen.

### What a snapshot holds

`Terminal.snapshot()` returns an immutable value with the visible rows, the history, the cursor, modes, the app's palette, the program's colors and generation. It copies no cells. Rows and the history ring are copy-on-write values, so a snapshot shares their storage, and the terminal copies one only when it changes something a snapshot still holds. Recycling follows the same rule. Clearing a row that the renderer's snapshot still shares only resets the terminal row's length. Its next write copies the cells first, so the snapshot's row stays untouched. A frame never changes under the renderer, and a live snapshot costs at most one copy for each row it holds that changes, about 1,024 rows at 80 × 24.

A renderer reads cells through `row[column]`, which returns a `Cell` with its text, width and resolved `style`, and caches each row's geometry by `row.generation`. Every write, erase and recycle stamps the row with a new screen revision, as creating a blank row does, so a cleared row never matches geometry cached for its old content. Both stay the same through every storage step, so the view doesn't change. The conformance harness checks after every step of every case that each generation names one row's cells.

When a reader resumes, `Terminal.ReplayWriter` writes VT bytes that redraw the screen. It tracks the client’s active style in `currentStyle` so adjacent cells with the same style need no intervening SGR. A link opens where its text starts and stays open across a row's end, and it closes wherever other text or an erased cell comes between. A link without an id gets an id of its own, so its pieces stay one link on the client. The writer redraws empty cells by erasing them, which keeps only a background. So printing over half of a wide character or inserting cells inside one blanks both halves, and a wide character that wraps blanks the last column it skips, in the pen's background, as erasing does.

No control moves the cursor to the pending wrap, so the writer prints the character before it again. Over a blank it prints an `x` and hides it. After DECSC or HTS has used the pending wrap, the writer erases the `x`. The normal screen's cursor gets to its pending wrap on the alternate screen, which keeps the column on the way back. On the alternate screen only an erased row or a fresh screen leaves the cursor over a blank, so erasing the row up to the cursor hides the `x`, and SU and SD end the pending wrap there.

## Modern Swift we use

- **Swift 6 language mode with strict concurrency.** The core has no isolation of its own. It's a `Sendable` value owned by the session’s internal actor. The public `TerminalSession` is a `@MainActor @Observable` class, like SwiftUI's `WebPage`, and publishes state such as `title` only when it changes.
- **`Span` and `MutableSpan` in hot loops.** `write(_:)` and the scanner read a `Span<UInt8>`, and printing writes rows through a `MutableSpan`. That keeps zero-copy access with compile-time lifetime safety.
- **`InlineArray` for parameters.** `Parameters` keeps a header's digits, colons and semicolons as they arrived, in a fixed 1 KiB `InlineArray`, and lends them to readers as a `Span`. A function converts only the numbers it reads, by position. CSI accepts up to 32 semicolon fields and 32 colon fields shared across the whole header, and the readers enforce both limits on stored and lent bytes alike. A header too long for the buffer compacts to what a reader can see, dropping leading zeros, digits past saturation and fields past those limits. SGR keeps at most five components of the current colon group, enough for an RGB color with a color-space identifier. An empty colon field stays distinct from zero.
- **Named values instead of raw integers.** Handlers receive enums such as `EraseRange` and `Mode`, never bare `Int` mode numbers. Raw numbers appear only at the boundary where a sequence is decoded.
- **Dictionary-style defaults.** `parameters[0, default: 1]` applies the rule that zero or omitted means the default, mirroring `Dictionary`'s `subscript(_:default:)`.
- **Names that follow the API Design Guidelines.** Functions are named by meaning, such as `.insertCharacters`, with the mnemonic and sequence form in the doc comment (`ICH, CSI Ps @`) so a search for either finds it.
- **`package` access** for everything below the README's public API.
- **Swift Testing.** Conformance cases run as one parameterized `@Test(arguments:)`, so each case reports on its own, under its name.

## What we avoid

- Dictionaries of closures, or a protocol with one conforming type per function. A `switch` is the table, compiles to direct calls and keeps every mutation of `self` visible.
- Macros or result builders for the dispatch. Plain Swift is easier to read and debug.
- Interpreting payloads inside the parser.
- Foundation, existentials, `Any` and key paths in ThrushCore. Embedded Swift can't compile a key path, so `map { $0.text }` stands in for `map(\.text)`.

## Building for WebAssembly

Because ThrushCore uses only the standard library, it also builds with Embedded Swift, which specializes every generic and leaves out runtime metadata. [Wasm](../Wasm) compiles the same sources into two WebAssembly modules for the `thrush` package, which each release attaches as `thrush-wasm.tgz`. Each has only the exports its entry point calls. The 235 KB module behind `thrush/core`'s small JavaScript `Terminal` writes and replays, for servers that keep terminals, and the 325 KB one behind `thrush`'s browser view writes and draws. The modules link none of the standard library's Unicode tables, so the core compares and hashes text by its bytes and walks scalars rather than characters, and their build fails to link anything that needs them. They import nothing from their host but random bytes to seed hashing. `scripts/test-wasm.sh` writes every program capture to both modules and to native ThrushCore, replays the core's module and draws the view's at each step and through the history, and requires the same replies, replays and drawings as native ThrushCore, byte for byte. CI runs it whenever the core changes, so code Embedded Swift can't compile fails there.

## Adding a control function

1. Add cases for the function to the conformance corpus, with omitted and zero parameters, its edges and a delivery split inside the sequence. Run `scripts/sync-conformance.sh --write` to record the reference’s cells, cursor, modes and replies. The new cases join the known gaps until Thrush matches them. [Conformance harness](../Tests/Fixtures/reference/conformance/README.md)
2. Add the named function to the appropriate family in [ControlFunctions.swift](../Sources/ThrushCore/Functions/ControlFunctions.swift). For example, `ControlFunction.CSI.cursorForward` has wire value `0x43` and the comment `CUF, CSI Ps C`.
3. Add its case to its family's `perform` in [Terminal.swift](../Sources/ThrushCore/Terminal.swift) and write it in the screen's five operations. The CUF case is `screen.move(toRow: screen.row, column: screen.column + parser.parameters[0, default: 1])`. The same subscript handles both missing and zero counts. A function longer than a line gets a helper beside the others in Terminal.swift. [Screen.swift](../Sources/ThrushCore/Screen/Screen.swift) changes only when the grid needs an operation the five can't express. A string function reads `parser.payload`, which the parser hands over only once the string has ended whole and within its limit.
4. Run `scripts/sync-conformance.sh --write` so the matching cases leave the known gaps. A case still listed there still differs, and the conformance tests show where it first differs. Then run `swift test` and `swift run -c release ThrushBench`. The benchmark checks each reference checkpoint before measuring the recording.

## Adding a key

1. Add a case to `Terminal.Input.Key` in [Input.swift](../Sources/ThrushCore/Input/Input.swift) and route the native key event to it. Keep committed text on the input method’s existing path.
2. In `encodeKey(_:modifiers:)`, choose the family and final byte or number. For example, Up uses `.cursor(UInt8(ascii: "A"))`, F1 uses `.ss3(UInt8(ascii: "P"))` and F5 uses `.numbered(15)`. The shared encoder applies the active cursor mode, the modifier parameter and any keyboard flags the program pushed. Numbered keys can specify which modifiers the view handles locally.
3. Record plain and modified presses using the reference keyboard evaluator. Add them to the [key encoding checks](../Tests/ThrushCoreTests/KeySequenceTests.swift) and the recorded input for the program that uses them.
