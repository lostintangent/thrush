# Emulator design

A terminal turns a program's stdout into an app for a person, much like a browser turns what a server sends into a page. The screen is the terminal's DOM, a grid of styled cells rather than a tree, and control functions are the calls a program makes to change it, such as moving the cursor, erasing a line or scrolling a region. The terminal performs them as they arrive and sends the person's keys and clicks back to the program as bytes (stdin).

ThrushCore is a terminal emulator with no window. Thrush is built from four things, and ThrushCore holds the terminal and the parts of the view and the client that read it, so every platform shares them.

- **The terminal** is a headless state machine. A program writes bytes, the terminal's parser splits them into text and control functions, and each one updates the terminal's state and its screen.
- **The view** shows the terminal to a person and takes their keys, pastes and clicks. The core holds input, which turns what the person does into the bytes the program expects, and the viewport, the screen as one person sees it, with the scroll and selection that are theirs alone. Each platform's view brings its own events and renderer.
- **The client** keeps the terminal in step with a program, which may run somewhere else, such as a shell on a server. The core holds replay, which brings the client's terminal to the same state as the server's when it attaches, or reattaches after losing its connection. Each platform's client brings its own WebSocket.
- **The server** keeps each shell running between clients. Its own terminal takes the shell's output, and a replay copies that terminal to a client.

A program's output changes the terminal, and so does the app when it resizes it, sets its theme or tells it about focus. ThrushCore knows nothing of sockets, native views or drawing, so the same core runs in a Mac app, an iPhone app, a browser and a server.

```
┌─────────────────────────────┬──────────────┐
│           The view          │  The client  │   the core's part of each,
│    input and the viewport   │    replay    │   built on the terminal
├─────────────────────────────┴──────────────┤
│                The terminal                │   changed by a program's
│    Parser → control functions → Screen     │   output and by the app
└────────────────────────────────────────────┘
```

[Terminal.swift](../Sources/ThrushCore/Terminal.swift) is the place to start reading, and each file opens by saying what it holds and why.

## The terminal

`Terminal` is a state machine. Its input is a program's bytes (its stdout), and its state is a screen and everything else the program sets. It has three parts:

- The [parser](#the-parser) splits bytes into text and control functions.
- The [control functions](#control-functions) change the terminal's state, its screen or both.
- The [screen](#the-screen) is the grid the program draws on.

`Terminal.write` takes a chunk of bytes and pulls tokens from the parser until the chunk runs out. Each token is one transition.

```
bytes ─▶ Parser ─┬─ text ─────────────▶ print
                 └─ control function ─▶ perform
```

Text prints at the cursor with the *pen*, the style the next text takes: its colors, bold, underline and link. A control function is performed. Some are questions, such as where the cursor is, and `perform` appends each answer to the reply `write` returns, which the client sends back to the program.

Besides the screen, the terminal keeps what a program sets about itself and its text:

- the pen, and the character sets that translate ASCII, such as DEC line drawing, in the four slots G0 to G3
- modes, such as autowrap, insert mode, origin mode, application cursor keys, mouse tracking and bracketed paste
- the colors a program set over the app's theme
- the program's title, working directory and progress, and the shape it gives the pointer
- whether a shell's command is running, between the [command marks](#the-screen) that start and end it, and whether its prompt still holds its mark for its end
- the [images](#images) a program sent, in the buffer that showed when they arrived, and the upload still arriving
- the last write's *events*, what the program tells the app rather than sets: the bells it rang, the notifications it posted, the commands it started and ended and the text it copied with OSC 52. The next write starts them over, so an app that reads them after each write hears each one once

### The parser

The parser finds where text ends and where each control function starts and ends, and names it. A control function is a command, such as "move the cursor up" or "print in green", written as a short sequence that usually starts with ESC. The parser knows nothing of what a function does, so adding one never changes it. A sequence starts with a *header*, which runs from its ESC to its final byte, or to the text of a string such as a window title. The parser reads a header in the order it's written: an introducer such as `[`, then a private marker, parameters, intermediates and a final byte, which together name the function. A header longer than 512 bytes, far past any a program writes, is ignored. A read can end anywhere, inside a character or a sequence, so the parser keeps the unfinished header from its ESC and reads it again as each byte arrives, and a split sequence reads exactly like a whole one.

Most of what a program writes is text, so the parser gets text to the screen fast. Text is read on its own path, apart from sequences. Printable ASCII is found 16 bytes at a time and handed over as a range of the chunk, with nothing copied, and other text is decoded into runs of up to 64 glyphs that carry their column widths. `TextScanner` does this inside the parser. It drops malformed bytes, so an interrupted `E2 82` before `Z` leaves only `Z`, and it ends text at a zero-width joiner, so the next glyph can join the emoji before it.

The parser holds a function's arguments until the next token: the `parameters` of a control sequence, such as `3;5` in `ESC [ 3 ; 5 H`, or the `payload` of a string, such as a window title. It keeps a payload only for a function Thrush performs, up to a size limit.

### Control functions

[ControlFunctions.swift](../Sources/ThrushCore/Functions/ControlFunctions.swift) names every function Thrush supports, in the six families the standards define: C0 controls such as line feed, escape sequences, control sequences (CSI), operating system commands (OSC), device control strings (DCS) and application program commands (APC), which carry kitty's [images](#images). `perform` switches on the family and then on the function, with one case for each, so the dispatch reads like the spec. Anything absent there is unsupported, and the harness says so.

A case reads its arguments from the parser and is written in the screen's five operations, a change to the terminal's state, or both. CUF, which moves the cursor right, is one line: `screen.move(toRow: screen.row, column: screen.column + parameter(0, default: 1))`. SGR, which sets the pen, is the one function `write` performs itself, since it never touches the screen. The cases live in Terminal.swift, and [Functions/](../Sources/ThrushCore/Functions) holds the state they set, such as the pen, character sets, links and colors.

### The screen

The screen is the grid a program draws on, the terminal's DOM, and it never sees an escape sequence. It has two buffers and shows one at a time. The *normal buffer*, where most programs print, is the only one with history. The *alternate buffer* is where full-screen programs such as Vim, less and htop draw, and they switch back when they quit. Control functions only ever edit the buffer that shows. Each buffer holds:

- **Cells in rows.** A cell holds one character and its style. A wide character such as 中 takes two cells, and a row remembers whether a wrap continued it from the row above, so a copy or a resize can put the line back together.
- **Command marks.** A shell's integration marks where each command's prompt starts, where its output starts and the exit status it ends with, using OSC 133, and the prompt's mark keeps that status. A command fails when it ends with a status other than 0 or 130, which a command stopped with ⌃C ends with, and a status that isn't a decimal number leaves none.

  A row keeps the *command mark* that lands on it, so the mark moves with its row through scrolling, history, a resize and a replay. Erasing the whole row or a reset clears it. Erasing the screen while the shell waits at its prompt moves the prompt's mark to the cursor's row, since ⌃L in zsh and bash homes the cursor and erases the screen, then draws the prompt again there.

  A command that erases its own prompt, or the row its output starts on, starts again on the first row the erase empties, where it prints next, so `clear; echo cleared` reads as one command with `cleared` as its output and its status. Its prompt moves there marked *erased*, since its output then starts on the prompt's own row, and erasing history while no prompt is on the screen moves it to the screen's top row, since `clear` erases history after the screen, where a long command's prompt has scrolled. While a command runs, the cursor's row counts as emptied when the erase takes all of it, from the first column or through the last. A reset forgets the prompt, so a command still running then ends without marking one. An end marks only a prompt that hasn't ended, so one whose prompt another function removed, such as DL, leaves an older command's status alone. A prompt after output without a final newline starts a fresh line first, so the output keeps its row.

  An app reads the last commands from the marks, each with its output, its status and whether it still runs. A prompt starts a command once the command runs, prints or ends with a status, so the prompt the shell waits at isn't one. A command's output runs to the next prompt, or for the newest, to the last text on the screen. The read takes the normal buffer even while the alternate screen shows, so a command that opened Vim reads what it printed before.

  An app can also ask whether the shell waits at its prompt, so a command it types will start and end where it hears it. That's from the prompt's A until its command starts, once the shell has shown it marks its commands by starting or ending one. A D with none running counts, since zsh and bash 4.4 end the last command before every prompt, the first included. bash 3.2 marks only its prompts, so it never waits at one this way, and fish ends only a command it ran, so it does from its first.

  A prompt's mark with `redraw=1` says the shell draws its whole prompt again at a new width, which a resize keeps its rows for. One with `click_events=1` says the shell takes a click on its command line as a left press in SGR, which input sends for a plain click at or below the prompt's first row while the shell waits there and no program tracks the pointer. The mark where a prompt ends, B, keeps the one cell where the command line starts, so the viewport can walk the cursor to a click on it with arrows. Only the newest counts, and a command's start, the next prompt, a resize, a reset or the alternate screen lets it go. `markCommand` in Terminal.swift gives the rules.
- **The cursor**, where the next character prints. Once a character fills the last column, the cursor waits at a *pending wrap*, and only the next character wraps.
- **The scroll region**, the rows that scrolling moves between. It's the whole screen until a program fences off rows that should stay put, such as a status line.
- **Tab stops**, every eight columns until a program sets its own.
- **History**, in the normal buffer only, the rows that new lines pushed off the top of a region starting at the top row, up to the terminal's history limit. The limit is 1,000 rows unless the app sets one from 0 to 10,000 when it makes the terminal. A row in history stays as it was, apart from a resize, which rewraps it, and a program erasing history, as `clear` does in many shells.

```
┌──────────────────────────┐
│ history                  │   rows pushed off the top
├──────────────────────────┤ ┐
│ $ make                   │ │
│ compiling parser.swift   │ │ scroll region
│ ▌                        │ │
├──────────────────────────┤ ┘
│ [=======>       ] 40%    │   a status line that stays put
└──────────────────────────┘
```

The alternate buffer starts blank each time a program switches to it, with the whole screen as its region and a tab stop every eight columns. Only its saved cursor and keyboard flags last from one visit to the next. Switching back finds the normal buffer's cells, region and tab stops as they were. The cursor keeps its place across the switch, unless the program used mode 1049, which saves the cursor on the way in and restores it on the way out.

An app can read the screen the program shows as text, the alternate buffer while it shows or else the normal buffer's rows, without history. Each row is a line, read as a copy reads it without its trailing spaces, so a row a program blanked by printing spaces reads as blank, and the blank rows after the last text are left out.

Control functions change the cells and cursor through five operations.

| Operation | What it does | For example |
| --- | --- | --- |
| `print` | Writes text into the cells at the cursor in the pen's style, and wraps at the right edge | A prompt, or a line of `ls` |
| `move` | Puts the cursor on a cell, and changes no cell | A carriage return, or Vim placing the cursor on the line it edits |
| `scroll` | Slides a range of rows up or down, and blanks the rows that open up | A line feed on the region's bottom row, or Vim opening a line above the cursor |
| `shift` | Inserts or deletes cells at a column, and slides the rest of the row along | A shell deleting a character in the middle of a command without redrawing the rest |
| `erase` | Blanks cells in a row, or whole rows, keeping the pen's background | `clear`, or a progress bar erasing the rest of its line |

A line feed, for one, is a `move` down, or a `scroll` when the cursor is on the region's bottom row. Each operation stamps the rows it changes with a new generation, so a renderer knows what to draw again.

Three changes rebuild the grid whole instead:

- **Resize.** The normal buffer rewraps its lines at the new width, history included, apart from the cursor's line, which the program redraws. It rewraps history and the screen as one list, line by line from the bottom up, and stops once history is full. A full history lets its oldest rows go first, whichever program wrote them, so a line that runs off its top keeps its end. A line's command mark stays on its first row.

  While the shell waits at a prompt marked `redraw=1`, the rows from the prompt's first row down to the cursor keep their count too, each cut or extended to the new width, since the shell moves up by the rows its prompt took and draws it again from there. At a continuation prompt the shell draws only the current line again, so narrowing there cuts the command's earlier lines where they pass the new width.

  The cursor stays on its line. The rows that narrowing adds to lines above it go into history, or on a screen that hasn't scrolled, move the cursor down as far as the bottom row. The rows it adds to lines below the cursor push rows off the bottom, which the program redraws. The rows that widening takes from lines above the cursor pull history down, and then the cursor up, and the rows it takes from lines below leave blank rows at the bottom.

  A shorter screen takes rows off the bottom, as far as the cursor's row, then moves rows from the top into history until the cursor fits. A taller one pulls the current program's history back down while the cursor is on the bottom row.

  The alternate buffer clips, since its program redraws it. The scroll region resets to the whole screen, and the program sets its own again once it hears the new size.
- **Switching** to the alternate buffer and back.
- **Reset**, which starts over on a blank normal buffer with no history.

### Following one chunk

A shell that prints a green prompt sends these 17 bytes.

```
ESC [ 3 2 m ~ / s r c ESC [ 0 m ␠ $ ␠
```

1. **The chunk arrives.** The client calls `Terminal.write` with a `Span` over the bytes, and `write` asks the parser for the first token.
2. **The parser reads a control sequence.** ESC `[` starts a control sequence. The parser scans past `32` to the final byte `m` and names the function, `.csi(.graphicRendition)`. The whole header is in this chunk, so the parser lends the range that holds `32` rather than copying it. Had the read ended between the digits, the parser would keep `ESC [ 3` and hand `Parameters` a copy of `32` once the `m` arrived.
3. **The pen changes.** `write` hands SGR to `pen.applySGR`, which selects palette color 2, green. Nothing on the screen changes, so the frame generation stays the same.
4. **Text takes the fast path.** `~/src` is printable ASCII, so the parser returns it as one range of the chunk. `Screen.print` stores the five bytes as cells in the green style in one pass, moves the cursor five columns and stamps the row with a new generation.
5. **The rest repeats.** `ESC [ 0 m` resets the pen, and ` $ ` is one more run in the default style.

Had the chunk ended with `ESC [ 6 n`, a cursor position request, `perform` would append `ESC [ 1 ; 9 R` to the reply that `write` returns.

## The view

A view shows the terminal to a person and takes what they do. Each platform's view brings its own events, renderer and accessibility, and the core holds the two parts every view shares, input and the viewport. Neither changes the terminal. Input sends bytes to the program, which answers with output like any other. The viewport keeps what belongs to the person alone, such as where they've scrolled and what they've selected, and the program never sees it.

### Input

`Terminal.encode` turns what a person does into the bytes the program expects, reading the modes its output set. A `Terminal.Input` is text, a paste, a key with modifiers, a pointer event, or a change of focus or appearance.

- **Keys** go through one table that maps each key to its sequence, with one rule for modifiers. Up sends `ESC [ A`, or `ESC O A` once the program turns on application cursor keys. Option is Meta on a character key, so Option-B sends `ESC b`, and text that Option composes arrives as text. A program that pushes kitty keyboard flags hears the chords legacy encoding can't tell apart, as [choices beyond the reference](#choices-beyond-the-reference) describes.
- **Pastes** turn line endings into carriage returns, and are wrapped in markers when the program asks for bracketed paste, so a program can tell a paste from typing. A bracketed paste leaves out every ESC, so no text in it can end the markers early and run what follows.
- **Pointer events** become reports only while the program tracks the mouse, in the format it chose.
- **Scrolling** reaches a program that reports the mouse, as wheel reports, or one on the alternate buffer, as Up and Down, one per row of travel. Otherwise a scroll moves the viewport and the program never hears it.
- **Focus and appearance** reach a program that set mode 1004 or 2031.

### The viewport

The viewport is the screen as one person sees it: which rows show and where they fall on the canvas. So it's where frames come from and where a point becomes a cell, a link or a selection, since a point means nothing until you know what shows under it. It also keeps the person's own state, which the program never sees: where they've scrolled in history, what they've selected or searched for, and the press in progress. [Viewport/](../Sources/ThrushCore/Viewport) holds what every renderer shares, so every platform scrolls, selects, opens links and draws the same way. It reads the terminal only through the copy `Terminal.snapshot()` makes for a reader, and each file explains its own rules.

- **Scrolling.** `Viewport` decides which rows show and keeps the person's place. At the latest output it follows what arrives, and away from it their place holds through output, a resize or a replay. [Scrolling](design/scrolling.md) explains the model.
- **Commands.** From the command marks, [Viewport+Commands.swift](../Sources/ThrushCore/Viewport/Viewport+Commands.swift) finds where ⌘↑ and ⌘↓ land, with the prompt of the command above or below the view's top at its top, or past the last command at the latest, and the view scrolls there. It finds the finished command beside a point in the grid's leading padding, where the command bar shows under the pointer and a click selects the command's output, and Select Output takes the command at the top. A failed command's prompt row draws a 5 point dot in the theme's red, halfway across the padding and down the row, with the bar a point right of its left edge so the two share a middle. The bars under the pointer and where a jump lands draw over the rows, and a failed command's hangs from the middle of its dot.
- **Pointer and selection.** [Viewport+Pointer.swift](../Sources/ThrushCore/Viewport/Viewport+Pointer.swift) decides what a press does: report it to a program that tracks the pointer or a shell that asked for clicks on its command line, select by character, word or line, open a link, or ask for a menu. By character, a selection runs between the cell edges nearest the press and the pointer, and an edge past a row's text is that text's end, so a press that moves less than half a cell selects nothing and stays a click. A drag held past the rows' top or bottom scrolls history that way a row at a time, faster the further past it is. A `Selection` counts its cells from the oldest row in history, so it stays on its text as history grows.
- **Links.** A program marks links with OSC 8, and `LinkFinder` finds `http` and `https` URLs a program prints as plain text. Where a link goes comes from its URI alone, as [Link+Destination.swift](../Sources/ThrushCore/Viewport/Link+Destination.swift) explains: a web page that opens at once, an app link that shows where it goes first, a file path to copy, or a link that only copies. `LocalAddresses` lists the pages on the shell's own computer that the screen's links name, newest first, by reading only the rows that changed since its last read, so a client can offer them.
- **Reading.** [Terminal+Lines.swift](../Sources/ThrushCore/Viewport/Terminal+Lines.swift) says which rows make one line across wraps. Copying, [find](design/find.md) and [AccessibleText.swift](../Sources/ThrushCore/Viewport/AccessibleText.swift), the one text VoiceOver reads, all read lines that way.
- **Frames.** `GridMetrics` turns a font's measurements into whole-pixel cells. `RowBuilder` turns the rows that show, with the selection, matches and links, into a `Viewport.Frame`, the quads for backgrounds, glyphs and lines a renderer draws, and `BoxDrawing` shapes the characters programs build boxes and bars from. Over the rows, the viewport draws a copy's glow, find's pop, the fade of text a delete key erased and the command bars. `TerminalTheme` and `Paint` resolve the app's colors with the program's. [Rendering](rendering.md#row-buffers) explains how a renderer draws them.
- **Time.** The core reads no clock. `TextBlink`, `CursorBlink`, `SynchronizedOutputGate` and each `Viewport.Animation` say what shows at a frame's time and when that next changes, as [when a frame draws](rendering.md#when-a-frame-draws) explains.

## The client

A client keeps a terminal in step with a program. When the program runs somewhere else, the server keeps a terminal for each program it runs, and a client that attaches, or reattaches after losing its connection, needs that terminal as it is now. A replay serves it. `Terminal.replay()` writes the bytes that bring a blank terminal of the same size to that state. The client's terminal reads them through its own parser like any output.

A replay isn't the bytes the program wrote. Those could run to gigabytes, most of them long since redrawn or scrolled away. A replay writes the outcome instead: the title, working directory, progress and colors, the normal buffer's rows as text, with the current program's history first so it scrolls into place, the alternate buffer when a program is on it, and the cursor, modes and keyboard flags. A progress bar the program redrew a thousand times replays as its last frame, and Vim's screen replays as the cells it shows rather than the edits that drew them. So a replay is lossless in what a person sees and in what the program's next bytes do, but not byte for byte.

That sets a rule for the terminal: it keeps nothing a replay can't restore, so a client that attaches later sees what a live one sees. Where the reference keeps more, Thrush lets it go. The conformance harness holds the rule after every write and resize of every case, resuming a terminal from the replay and requiring it to match the live one, as [its replay check](../Tests/Fixtures/reference/conformance/README.md#replays) describes.

Some states have no sequence of their own, so `Terminal.ReplayWriter` finds a way there:

- An empty cell is redrawn by erasing it. Every blank the screen makes holds only a background, whether erased, scrolled or shifted in, or left where half a wide character was overwritten, so erasing rebuilds it exactly.
- A link opens where its text starts and closes where other text comes between. A link without an id gets one, so its pieces stay one link in the client's terminal.
- A command mark is set again with OSC 133 just before its row draws, and a prompt's carries the shell's `redraw=1` and `click_events=1`. A prompt's exit status comes from a command that starts and ends on its row with that status. At the last mark, the client's command catches up with this terminal's. Where the command line starts is set again with B after the screen draws, on the row below when the prompt ended at the last column. A prompt erased while its command ran is set again with A, C and an erase from its row's first column, through the same rule. A command still running starts again. With none running, a D that ends nothing says again that the shell marks its commands.
- A cluster's whole text is written, so it joins again. Two cells a function kept apart, such as 🇯 and 🇵 printed with a color change between, would join if printed side by side, so the writer breaks the run of text before any cell that `joinsPrevious(at:)` says would join.
- No control moves the cursor to a pending wrap, so the writer prints the character before it again. Over a blank it prints an `x` and erases it in the blank's style, or prints the `x` on the alternate buffer and switches back, since the cursor keeps its place and the alternate buffer is discarded.
- Each buffer's [images](#images) go just before its rows, oldest first, in chunks with `q=2`, so the client's terminal holds the same images in the same order and answers nothing. An upload still arriving goes after the screen, as far as it got.
- It ends with the control or character the last read left unfinished, which the parser keeps, so the next live byte completes it.

The writer also tracks the pen its bytes have set so far, so neighboring cells in one style need no SGR between them. It writes bytes and reads each row's stored cells, with no String for each cell, since 10,000 rows of history at 200 columns run to two million cells.

## Widths and clusters

A program lays out its text by the columns it counts, so Thrush has to count the same, or the cursor, a table's borders and wrapped lines land where the program didn't put them. Width libraries such as string-width, Rust's unicode-width and Python's wcwidth count a flag, a skin tone, a family or ❤️ as one character two columns wide, and so does Thrush. Programs that count each scalar on their own, such as bash, zsh and Vim, misplace the cursor after one, as they do in any terminal that clusters.

### Widths

Widths are Unicode 11's, as the reference counts them, except that every scalar in U+1F000 to U+1FFFF that Unicode 18 makes wide is wide, such as 🫠 🩷 🪿 and 🫩. [generate-widths.mjs](../Tests/Fixtures/reference/generate-widths.mjs) writes the table from the reference's Unicode 11 provider and Unicode 18's `EastAsianWidth.txt` and `emoji-variation-sequences.txt`, each checked against its SHA-256.

One more value marks a narrow emoji, a narrow scalar that Unicode gives an emoji presentation sequence, such as ❤ ⚠ © ☝ 🏳 and the keycap bases `#`, `*` and `0` to `9`. `ColumnWidth.of` reads it as 1, and only the joining rules tell it apart.

### Joining

Thrush always clusters. `DECRQM ?2027` answers 3, permanently set, and setting or resetting the mode changes nothing, so there's no mode to keep or replay. Neovim reads 3 as set, Bubble Tea v2 counts graphemes on 1, 2 or 3, and Claude Code and Codex never ask.

A scalar can join the character before the cursor only when it follows text with no control function between, even across writes. A resize keeps that only where printing could have left the cursor, so a replay can always print its way back. Then:

1. A zero-width scalar joins. A variation selector 16 after a narrow emoji makes it two columns.
2. A regional indicator after a lone regional indicator joins it, and the flag is two columns. A lone one is one column.
3. A skin tone modifier after an emoji joins it and makes it two columns. After anything else it's a wide character of its own.
4. After an emoji ending in a zero-width joiner, an emoji joins, and the cluster keeps the wider of the two widths.
5. Anything else starts a new cell. A variation selector 15 doesn't narrow, and Indic and Hangul print as Unicode 11's widths place them.

An emoji here is a narrow emoji, or a wide character in U+2190 to U+2BFF or U+1F000 to U+1FFFF, apart from regional indicators and skin tones. A combining mark over a blank is dropped, which happens only after a wide character didn't fit at the last column with autowrap off.

A cluster that grows to two columns prints as a wide character at its column would, so a stored cell never widens when it's printed again:

- Mid-row, the next cell becomes its second half, blanking the other half of any wide character there, and the cursor moves one more column. In insert mode the row shifts one more column.
- At the last column with autowrap on, its cell is blanked and the whole cluster prints at the start of the next row, which is marked wrapped.
- At the last column with autowrap off, the scalar that would widen it is dropped.

In the code, plain text stays on the fast path. Decoding gives a regional indicator, a skin tone modifier and the glyph after a zero-width joiner the zero-width flag, so each prints on its own as a combining mark does, at the width `ColumnWidth.of` gives. `print` asks the row's `width(joining:)` how wide the character before the cursor becomes once the scalar joins it, or nil when the scalar starts a character of its own. The replay asks the same question, so printing and replay can't drift. `RowBuilder` keys a cluster's glyph by its whole text, so Core Text and the browser's canvas shape each flag, tone and family as one glyph.

The conformance cases that print emoji sequences play on a reference that loads its graphemes addon, as [the harness](../Tests/Fixtures/reference/conformance/README.md) explains. The `claude-emoji` recording has Claude Code pad a Markdown table of emoji by string-width, so a width Thrush gets wrong shows as a broken border.

## Images

A program shows an image with [kitty's graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/) through its Unicode placeholders, as toy shows avatars and pictures. The image travels once, and then text shows it:

```
ESC _ G a=T,U=1,f=100,q=2,i=42,c=4,r=2,m=1 ; ‹PNG in base64, 4,096 bytes› ESC \
ESC _ G m=0 ; ‹the rest› ESC \
ESC [ 38;2;0;0;42 m   U+10EEEE U+0305 U+0305   U+10EEEE U+0305 U+030D   …
```

The commands send image 42, a PNG, in chunks, and give it a box 4 columns wide and 2 rows tall. Each cell of the box is then a *placeholder*, U+10EEEE, whose foreground names the image, 42 in a direct color or an indexed one, and whose two combining marks name its row and column in the box. The marks come from kitty's list of 297, so a box is up to 297 cells on a side, and a third mark gives the id's high byte. A placeholder may leave marks out and take them from the placeholder to its left, by the spec's three rules.

To the screen a placeholder is text. It's one column wide, its marks join it as a cluster, and it scrolls, wraps, reflows, erases and replays like any character, so a program that knows nothing of images, such as tmux or Vim, moves a picture by moving its text. Only the viewport reads it as part of an image, and copying, find and VoiceOver read it as a space.

**Commands.** The parser keeps an APC's payload when it starts with `G`, within the limit every string has, and ignores any other. The terminal performs four commands.

| Command | What Thrush does |
| --- | --- |
| `a=T,U=1,f=100,t=d` with `i`, `c` and `r` | Takes a PNG in the command, or in chunks while `m=1`, and gives it its box. An id sent again replaces its image. |
| `a=d,d=i` or `d=I` with `i` | Deletes the image, and ends an upload still arriving. |
| `a=q` with `t=d` | Answers whether the image would load, and keeps nothing. A PNG that `T` would take hears OK. Raw pixels, such as the one pixel of RGB the spec's own probe sends, hear `EINVAL`, so a program that would send them keeps drawing its own way. |
| `a=q` with `e=T` | The feature query. It answers with `e=T` and each key it asks about that Thrush supports for `T`, which are `U=1`, `f=100`, `c` and `r`, and leaves an upload arriving. |

An answer carries the command's `i`, as `ESC _ G i=42 ; OK ESC \` or an error such as `ENOSPC:`. `q=1` quiets the OK and `q=2` the errors too, and a command without `i` hears nothing. Everything else answers `EINVAL`: placing an image at the cursor rather than with placeholders, which kitty's `icat` and Yazi do, placement ids, animation, relative placements, files, shared memory, compression and raw pixels. Thrush takes no Sixel or iTerm2 images either. `CSI 16 t` asks for a cell's size in pixels, which a program draws its images at. The view tells the terminal the size its font and scale give, and the terminal answers `CSI 6 ; height ; width t`. A terminal no view shows, such as a server's while its shell has no client, doesn't know it and leaves the question unanswered.

**What the terminal keeps.** It keeps each image's PNG, its box and its width and height from the PNG's header, and never decodes it, so a server holds only what it was sent. Each buffer keeps the images that arrived while it showed, as it keeps its cells, so the alternate buffer's go when a program leaves it and RIS drops them all. Erasing text leaves images alone, as the spec says.

A terminal holds up to 64 MiB of images, counted as kitty and Ghostty count, in decoded pixels, width × height × 4, which is what the views' textures cost. That's at least two full-window Retina images or a thousand 128 × 128 avatars, and twice the 32 MiB toy keeps to, so toy's own deletes always come first. It also holds at most 32 MiB of PNG bytes, which keeps a replay carrying every image, about 43 MiB in base64, inside the protocol's 64 MiB. An image that takes the terminal past either drops the others, oldest sent first, until it fits. An image past either alone, or over 10,000 pixels on a side, is refused with `ENOSPC`. Only the bytes decide what goes, so a server and its client drop the same images.

**Drawing.** `RowBuilder` reads each row's placeholders into one quad for each run of cells in a row of an image, and each frame lists every image the terminal keeps, so a renderer keeps their textures while they're out of view, as [rendering](rendering.md#images) describes.

The reference draws no images and ignores APC, so the tests for images take their bytes from kitty's spec and from toy.

## Choices beyond the reference

The programs Thrush serves define what each byte should do, and a pinned reference emulator is an independent witness. The conformance harness feeds it and Thrush the same bytes and lists every difference with its reason. A difference is a reference defect when the reference is wrong, such as a crash, a dropped character or state a replay can't rebuild, and a known gap when no workflow needs the behavior yet, such as X10 mouse reports.

Where a workflow needs something the reference doesn't do, Thrush does what the workflow needs. The reference sends none of the replies these choices send, so the harness lists them as reference defects.

- **A theme change never undoes the program.** The colors a program sets last until it restores them, where the reference discards them when its theme changes. The server that replays a client never sees the app's theme, so keeping them is how a theme change and the next resume show the same colors. [Colors a program sets](design/README.md#colors-a-program-sets)
- **A program can follow the app between dark and light.** A program that sets mode 2031 hears `CSI ? 997 ; 1 n` when the app's theme turns dark and `CSI ? 997 ; 2 n` when it turns light, and DECDSR 996 asks for the current one, as Contour's [color palette update notifications](https://github.com/contour-terminal/contour/blob/master/docs/vt-extensions/color-palette-update-notifications.md) define. The theme's background decides, dark when white text contrasts with it more than black does, and colors the program set never count. Where the spec is silent, Thrush does what [Ghostty](https://github.com/ghostty-org/ghostty/blob/69023b81/src/terminal/Terminal.zig) does: setting the mode sends nothing, DECRQM reports it, DECSTR keeps it and RIS clears it. A headless terminal has no theme, so it leaves DECDSR 996 unanswered.
- **A program can copy to the device's pasteboard.** OSC 52 copies text, so a yank in Neovim, Helix or tmux reaches the device in the person's hands, even when the program runs on another machine. Every selection a program names copies to the one pasteboard. A read with `?` goes unanswered, so a program can't see what the person copied elsewhere, and a copy is capped near 7.5 MB. XTGETTCAP answers only Ms, the capability that says how to copy, so a program that asks first, as Neovim does, learns it may. Every other name goes unanswered, so no reply carries a program's text back to it as input.
- **A program can tell it's in Thrush.** DA2 answers as xterm does, so programs that read it keep working, and XTVERSION, `CSI > q`, answers `DCS > | Thrush ST`, the name alone, so a program such as `toy` knows it can post notifications with OSC 777.
- **A program can shape the pointer.** OSC 22 names a CSS cursor, such as the `ew-resize` toy sends as the pointer reaches a pane's edge, and an empty name gives the view back its own, the I-beam. A name is up to 32 lowercase letters and hyphens, so kitty's stack of shapes, X11's names and an image's `url()` change nothing. The Mac view shows the Mac's cursor for the name, and the browser view shows the name itself, and each shows the I-beam for a name it has no cursor for. A link under the pointer still shows the pointing hand, and the arrow still shows beside a finished command. Over a view an app draws above the terminal, the pointer is that view's, on the Mac as in a browser, and no shape, link or tooltip of the terminal's shows through it. DECSTR keeps the shape, RIS gives the view back its own and a replay sets it again.
- **A program can show images.** kitty's Unicode placeholders show a PNG in the cells a program prints, which the reference ignores, as [Images](#images) describes.
- **A program can tell Shift-Enter from Enter.** Legacy encoding sends both as a carriage return, so Claude Code and Codex ask for the [kitty keyboard protocol](https://sw.kovidgoyal.net/kitty/keyboard-protocol/), which Thrush supports with flags 1 and 4. Flag 1 reports Escape and every chord legacy encoding can't tell apart as `CSI code ; modifiers u`, so Shift-Enter sends `CSI 13 ; 2 u`. A key's code is the character it types alone, and flag 4 adds what it types with Shift, so Control-Shift-A sends `CSI 97 : 65 ; 6 u` and Control-Shift-2 on a US keyboard sends `CSI 50 : 64 ; 6 u`. Only the platform knows its keyboard's layout, so it names both characters, and the browser, which sees only what a key types, names a letter by its cases and any other key by what it typed. Other keys keep their usual bytes, except that the cursor keys ignore application mode. Each buffer keeps its own stack of up to eight pushes, which a replay hands on whole, and `CSI ? u` reports the flags Thrush applies. DECSTR and RIS empty both stacks, so a program that resets the terminal as it exits leaves keys reported the usual way.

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
| A run of glyphs at or past a row's last used cell is stored in one loop, which joins combining marks itself and leaves overwrites, wraps and the rest of an emoji sequence to the one-character writers | `Screen.print` for a span of glyphs | wide +157%, shell +134% |
| ASCII written past a row's last used cell takes its own branch | inside `Row` | sgr +4.4% |
| Widths come from two table lookups, a scalar's 256-scalar page and then its two-bit width. Pages repeat across the code space, so the table's 4,352 page indices and 102 distinct pages take 10,880 bytes | `ColumnWidth.of` | It's the width table itself |

**Control functions**

| Technique | Lives behind | Removing it costs |
| --- | --- | --- |
| A control sequence with no more than a private marker and parameters before its final byte, as nearly all have, is read in one inlined pass. `Parser.header(in:from:)` reads any other header | `Parser.readControlSequence` | codex +29%, vim +19%, cursor +17%, sgr +17%, shell +8% |
| A whole header's parameters are lent from the chunk, not copied | `Parameters.lend`, read by `perform`'s `parameter` and `write`'s SGR case | sgr +4.3% |
| A whole sequence's parameter bytes are found as one run, by a scan kept out of line | `Parser.endOfParameters`, used by `readControlSequence` and `header(in:from:)` | sgr +3.8%, cursor +2.1%, codex +2.1% if inlined |
| A string's text is read as runs | `Parser.readSequence` | codex +22.8% |
| Base64 decodes inline in each caller | `Base64.decode`, for OSC 52 and images | a 10 MB copy +3.1% out of line |
| SGR applies its parameters as it reads them, in order | `Style.applySGR`, one reader kept out of line | sgr +41%, codex +21.5%, vim +17%, sgr +8% if inlined |
| Each family's functions are performed by their own small function | `perform`'s family switch | scroll +10.3%, region +6.1%, ascii +5.1% |
| C0's `perform` stays small enough to inline into `write`, with tabs and backspace kept out of line | `Terminal.tab` and `Terminal.backspace` | scroll +8.9%, region +3.4%, ascii +2% in cycles if tabs inline, scroll +1.4% if backspace does |
| DCS's `perform` also inlines into `write`, with its DECRQSS answer built out of line | `Style.statusString` | sgr +2.9% to +4.7% in cycles if inlined |
| Every cut through a wide glyph is checked inline, with the repair kept out of line | `Row.clearWideGlyph` | sgr, vim and shell +3% to +4% in cycles if the check goes out of line with it |
| Hot helpers are always inlined | `TextScanner`, `Parser`, `Parameters` and `GraphicsRendition` | wide +39.5%, cursor +29%, sgr +20.8%, codex +10.9% |

**Storage**, described in the next section

| Technique | Lives behind | Removing it costs |
| --- | --- | --- |
| History is a ring | `History` | scroll +2047%, ascii +1729% |
| Rows are recycled, never allocated | `History.append` and `Screen` | scroll +170%, ascii +144% |
| A full history's swap inlines into every scroll, and filling it stays out of line | `History.append` | scroll +6.1%, ascii +6% in cycles |
| History's slots live in pages of 256 rows | `History` | a full 10k history with a reader's copy held +1,710%, and at 1k +84% |
| Appends write to a page held apart from the others, so they check one array for sharing | `History.append` and `History.open(page:)` | scroll +3.8%, ascii +3.1% |
| The visible rows are a ring | `Screen`'s buffers | scroll +91%, ascii +80% |
| Scroll regions rotate in place, as do the cells after an inserted or deleted character | `Array.rotate` in Rotation.swift | region +2696% |
| A rotation moves its elements in three block moves, without retaining or releasing them | inside `Array.rotate` | region +42% with swaps. A stream of character insertions and deletions +42% with a loop of single cells, though no comparison workload edits a line |
| Clearing a row resets its length instead of blanking its cells | `Row.clear` | ascii +12.6%, scroll +12.3% |
| Rarely taken row paths are kept out of line | `Row` | scroll +1.8% to +9.2% across code layouts |
| A row is padded to 64 bytes, a power of two, so scrolling a region and filling history move whole rows faster | `Row` | region +1.6%, scroll +1.8%, ascii +1.1%, and region +4% in cycles |

Size has one rule of its own. A cold helper that several callers share stays out of line, so the browser's module carries one copy of it rather than one in each caller. Each such helper says so where it lives, such as `Row.truncate`, which every resize shares.

## Storage

Storage is shaped so that printing writes each cell once, scrolling moves no cells and steady output allocates nothing, while a renderer keeps reading the frame it was handed.

- **A row reserves its width once.** A row stores the cells it has written and a length that counts the ones in use. The columns from the length on are blank in the default style, so a new blank row holds nothing. The first write reserves the full width. Text past the stored cells is appended rather than filled with blanks and then overwritten, so a growing row never reallocates.
- **Clearing a row resets its length.** The cleared row keeps its cells, and the next write overwrites them in place. A write that starts past the length blanks only the gap before it, so cells past the length are never read and never need clearing.
- **A cell is 4 bytes of plain data.** `StoredCell` holds the glyph in its low 23 bits and `stylePosition`, which selects a style from the row, in its top 9. The glyph is a scalar in 21 bits and two bits for its width. One marks a wide character, the other a cell of no width, such as the column a wide character spills into, and a cell with neither takes one column. A blank cell in the default style is all zero bits, so blanking cells is a memset and printing a run stores one word per cell. A character of several scalars, such as a letter with combining marks or a flag, keeps its string in the row's cluster table, keyed by column. Clearing the row empties the table but keeps its storage, so the next mark on a recycled row doesn't allocate a table.
- **A row stores each style once.** The row keeps a short list of the styles its cells use, and each cell holds a position in that list. Printing finds the pen once per run. The default style needs no entry, and a run in the style added last reuses that entry. The list travels with its row, so a row in history or in a reader's copy reads on its own, and a list that fills twice the row's width drops the styles no cell uses. It starts with room for eight styles and doubles from there, so a row in history keeps room for about the styles it used.

  Position 0 names the default, 1 to 510 name the listed styles, and 511 names the row's overflow. The overflow follows the 510 listed styles in the same list, one style for each column, so a cell at position `n` reads `styles[n - 1]` and a cell in the overflow reads `styles[510 + column]`, one index either way. Only a row wider than 510 columns can use more styles at once, such as an image on an ultra-wide window. Once a row's cells overflow, the row stops compacting until it's cleared, so each new style doesn't scan the row again.

  A style is two 64-bit words. The first packs both colors, eight flags and the underline style, and the second holds the underline color and a link number, so comparing two styles is two compares. Output that changes style on every cell pays for the list, about 6% of the SGR workload's time.
- **A link is a number in the style.** OSC 8 opens a link, and the screen's link table gives it a number that the pen carries until OSC 8 closes it. SGR 0 and restoring the cursor leave the open link alone, and erased cells hold no link. A link with an id keeps one number, so text a program redraws or splits across rows stays one link. The table frees a number once no cell on either screen or in history holds it and the pen doesn't, and checks only now and then, so the cost per link stays small. A target longer than 2,083 bytes or an id longer than 250 opens no link, the lengths VTE and iTerm2 accept. A reader's copy holds only the table's entries, and `terminal.link(for: style)` returns a cell's link.
- **A line feed recycles a row.** Once history is full, `History.append` hands back the row it evicts, and the scroll clears it in place as the new bottom row. It keeps its reserved width, so scrolling at full speed allocates nothing. Erasing the display clears whole rows in place the same way.
- **A scroll region rotates.** Scrolling inside a region rotates the row slots between its margins, and the row that leaves becomes the new blank row, cleared in place. No row is copied, retained or released. Index, reverse index, inserting and deleting lines and scrolling up and down share the same rotation.
- **The screen and history are rings.** The visible rows rotate through a circular index, so a full-height scroll moves one index. History is a ring, no longer than its limit, that keeps its oldest row at index zero. Its slots live in pages of 256 rows, so a reader's copy that shares them costs the next scrolled line one page rather than all of history. When a new program replaces one that ended, the client moves the previous program's normal buffer into the same ring. The first live row starts blank. An absolute index marks where previous programs end, so eviction advances through older and newer output in order. A reconnect reconstructs only the current program from the server's replay. A resize reflows the previous programs' rows at the new width and keeps them above the live screen.

### What a reader's copy holds

`Terminal.snapshot()` returns a copy of the terminal for a reader to hold while the terminal goes on writing, as a view holds the one it draws. It copies no cells. Rows and the history ring are copy-on-write values, so the copy shares their storage, and the terminal copies one only when it changes something the copy still holds. Whatever else the copy shared, the next write would copy whole, so it leaves out what only writing needs: a sequence still arriving, which can hold megabytes of an OSC 52 copy, as the last write's events can, the ring the screen's rows turn in, and the bookkeeping that numbers new links. A copy is for reading, and writing to it, replaying from it or starting a shell in it isn't supported. Recycling follows the same rule. Clearing a row that the renderer's copy still shares only resets the terminal row's length. Its next write copies the cells first, so the copy's row stays untouched. A frame never changes under the renderer, and a held copy costs at most one copy for each row it holds that changes, and one copy of history's list of pages and of each page that lines scroll into while it's held.

The viewport keeps the copy it shows behind a reference, so the viewport stays small and its own copies don't move the whole terminal. It builds the rows it shows from the copy, the screen's and as many from history as a scroll, a taller canvas or a resize's wait brings into view.

A renderer reads cells through `row[column]`, which returns a `Cell` with its text, width and resolved `style`, and caches each row's geometry by `row.generation`. Every write, erase and recycle stamps the row with a new generation, as creating a blank row does, so a cleared row never matches geometry cached for its old content. Both stay the same through every storage step, so the view doesn't change. The conformance harness checks after every step of every case that each generation names one row's cells.

## Writing Swift for the core

- **Swift 6 language mode with strict concurrency.** The core has no isolation of its own. It's a `Sendable` value owned by the client's internal actor, which reads what it needs after each write, and nothing in the core calls back into it. The public `TerminalClient` is a `@MainActor @Observable` class, like SwiftUI's `WebPage`, and publishes state such as `title` only when it changes.
- **`Span` and `MutableSpan` in hot loops.** `write` and the scanner read a `Span<UInt8>`, and printing writes rows through a `MutableSpan`, so the core reads and writes without copying or unsafe code, and the compiler checks every lifetime. The one unsafe exception is the rotation [where the speed lives](#where-the-speed-lives) measures.
- **Parameters read where they are.** A whole header's parameters stay in the chunk they arrived in, and `Parameters` keeps a copy of a split header's. Either way it lends them as a `Span`. A function converts only the numbers it reads, by position, and each saturates at 65,535, past any grid, color or mode, so adding a count to a position can't overflow even in WebAssembly's 32-bit `Int`. [Parameters.swift](../Sources/ThrushCore/Parser/Parameters.swift) gives the limits on fields.
- **Named values, not raw integers.** Functions receive enums such as `EraseRange` and `Mode`. Raw numbers appear only where a sequence is decoded, and `parameter(0, default: 1)` applies the rule that zero or omitted means the default, with the label of `Dictionary`'s `subscript(_:default:)`.
- **Names by meaning.** Functions are named as the API Design Guidelines ask, such as `.insertCharacters`, with the mnemonic and form in the doc comment (`ICH, CSI Ps @`) so a search for either finds it.
- **`package` access** for everything below the README's public API.
- **Swift Testing.** Conformance cases run as one parameterized `@Test(arguments:)`, so each case reports on its own, under its name.

The core avoids:

- Dictionaries of closures, or a protocol with one conforming type per function. A `switch` is the table, compiles to direct calls and keeps every change to `self` visible.
- Macros or result builders for the dispatch. Plain Swift is easier to read and debug.
- Interpreting payloads inside the parser.
- Foundation, existentials, `Any` and key paths. Embedded Swift can't compile a key path, so `map { $0.text }` stands in for `map(\.text)`.

## Building for WebAssembly

Because ThrushCore uses only the standard library, it also builds with Embedded Swift, which specializes every generic and leaves out runtime metadata. [Wasm](../Wasm) compiles the same sources into three WebAssembly modules for the `thrush` package, which each release attaches as `thrush-wasm.tgz`. Each has only the exports its entry point calls. The module behind `thrush/core`'s small JavaScript `Terminal` writes and replays, for servers that keep terminals, and the one behind `thrush`'s browser view writes and draws, and runs each client's protocol state. The third runs the server's protocol state for `thrush/core`'s `TerminalServer`. The modules link none of the standard library's Unicode tables, so the core compares and hashes text by its bytes and walks scalars rather than characters, and their build fails to link anything that needs them. They import nothing from their host but random bytes to seed hashing and, where the protocol's state runs, a `perform` that hands the driver each action. `scripts/test-wasm.sh` writes every program capture to the view's and the core's modules and to native ThrushCore, replays the core's module and draws the view's at each step and through the history, and requires the same replies, replays and drawings as native ThrushCore, byte for byte. CI runs it whenever the core changes, so code Embedded Swift can't compile fails there.

## Adding a control function

1. Add cases for the function to the conformance corpus, with omitted and zero parameters, its edges and a delivery split inside the sequence. Run `scripts/sync-conformance.sh --write` to record the reference’s cells, cursor, modes and replies. The new cases join the known gaps until Thrush matches them. [Conformance harness](../Tests/Fixtures/reference/conformance/README.md)
2. Add the named function to the appropriate family in [ControlFunctions.swift](../Sources/ThrushCore/Functions/ControlFunctions.swift). For example, `ControlFunction.CSI.cursorForward` has wire value `0x43` and the comment `CUF, CSI Ps C`.
3. Add its case to its family's `perform` in [Terminal.swift](../Sources/ThrushCore/Terminal.swift) and write it in the screen's five operations. The CUF case is `screen.move(toRow: screen.row, column: screen.column + parameter(0, default: 1))`. The same reader handles both missing and zero counts, wherever the header arrived. A function longer than a line gets a helper beside the others in Terminal.swift. [Screen.swift](../Sources/ThrushCore/Screen/Screen.swift) changes only when the grid needs an operation the five can't express. A string function reads `parser.payload`, which the parser hands over only once the string has ended whole and within its limit.
4. Run `scripts/sync-conformance.sh --write` so the matching cases leave the known gaps. A case still listed there still differs, and the conformance tests show where it first differs. Then run `swift test` and `swift run -c release ThrushBench`. The benchmark checks each reference checkpoint before measuring the recording.

## Adding a key

1. Add a case to `Terminal.Input.Key` in [Input.swift](../Sources/ThrushCore/Input/Input.swift) and route the native key event to it. Keep committed text on the input method’s existing path.
2. In `encodeKey(_:modifiers:)`, return the key's letter or number. For example, Up returns `letter("A", ss3: modes.applicationCursorKeys)`, F1 returns `letter("P", ss3: true)` and F5 returns `numbered(15)`. The two forms add the modifier parameter and follow any keyboard flags the program pushed. A numbered key can name the modifiers it ignores outside the kitty protocol.
3. Record plain and modified presses using the reference keyboard evaluator. Add them to the [input tests](../Tests/ThrushCoreTests/InputTests.swift) and the recorded input for the program that uses them.
