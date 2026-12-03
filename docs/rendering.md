# Rendering

`TerminalView` draws terminal state with Metal, through the renderer in [Renderer/](../Sources/Thrush/Renderer). This document covers how shell output reaches a frame, when that frame draws, what it prepares and how it draws the characters programs build boxes and bars from. [The app benchmark](../Benchmarks/app.md) measures the result.

## From output to a frame

The session reads shell output on its own actor and never waits for the view. After each read, it applies the bytes to its `Terminal` and offers the screen snapshot to the view's `OutputMailbox`. The new snapshot replaces any snapshot still waiting there, and at most one wakeup to the main actor is queued at a time. Each frame starts by taking whatever is waiting, before it measures its layout, so it shows everything that arrived before it started and a held grid that the output completes releases in the same frame. A frame's receipt time is when the oldest bytes it includes arrived, so latency counts from the oldest output on screen. Each `Output` carries that receipt, and output that replaces a snapshot not yet drawn, in the mailbox, under synchronized output or waiting for an iPhone turn to end, keeps the earlier one. A resize reaches the view the same way, as the server's answer or as an app transport's own resize, so no screen from before it can draw after it. It brings no bytes, so it adds no receipt.

Some updates have to arrive in order rather than as the latest snapshot. These are the start and end of synchronized output, replay, shell replacement and exit. The view presents any waiting output before it applies one of them.

## When a frame draws

A program often writes one change in several pieces a fraction of a millisecond apart, such as a clear followed by the next prompt. A frame drawn between two pieces shows half the change for a whole refresh. So `FramePacer` draws program output once its writes pause for 1 ms, and at most once per display refresh.

```
 deadline N-1  refresh N-1                       deadline N        refresh N
      │             │                                 │                 │
      │        output  output                         │                 │
      │          ▼       ▼                            │                 │
  ────┼──────────┼───────┼───────┬────────────────────┼─────────────────┼──
      │                  ├─ 1 ms ┤                    │◀──── margin ───▶│
      │                        draws                  │                 │
      ├──────────── the window for refresh N ─────────┤

  The frame draws 1 ms after the last output. Output that is still
  arriving at the deadline draws then.
```

`FramePacer.Schedule` holds the rules as a pure value that the pacer feeds with display link ticks and frame costs.

- **The refresh grid.** Each display link tick reports when its refresh will show. The schedule averages the interval over every refresh since it last lost the beat. That lets it predict refreshes on the display's own cadence while the link is paused. A new refresh rate, such as ProMotion changing speed, starts a new measurement.
- **The deadline.** A frame must start `margin` before its refresh. The margin is the slowest recent frame's cost plus 1 ms for the timer's wakeup and for the compositor to pick up the finished frame. It never takes more than three quarters of a refresh. A frame's cost runs from when it was due until its GPU work ends. A slower frame raises the cost at once, and faster frames bring it back down by an eighth each.
- **The quiet window.** The frame draws once output has paused for 1 ms, so pieces written less than 1 ms apart share a frame unless they straddle the deadline. Output that keeps arriving draws at the deadline, so a long log still shows once per refresh.
- **One frame per refresh.** The compositor shows each frame for at least one refresh. A second frame for the same refresh would show a refresh late, so output that arrives after a frame drew waits for the next refresh. Its frame draws no earlier than the drawn refresh's deadline, and output until then joins it.
- **The cost to echo.** The pause is the only wait, so an echo draws 1 ms after it arrives on any display. It shows a refresh later than an immediate draw only when that millisecond carries it past the moment the compositor takes the refresh's frame. That's about 6% of keystrokes at 60 Hz and 12% at 120 Hz.

Waiting longer in each refresh would merge pieces further apart, but a late frame makes its refresh only if the compositor takes frames where the display link says. A virtual Mac takes them about 10 ms early, which would show every late frame a refresh late. On a physical iPhone and an unlocked Mac, each drawable's `presentedTime` measures where the compositor takes a frame against the display link's target. If the target holds there, output that begins early in a refresh can wait until just before its deadline, so bursts the network spreads wider than 1 ms still share a frame.

One strict dispatch timer on the main queue wakes the pacer at the draw time. It runs on the same host clock as `CACurrentMediaTime`. Each new output moves the timer later, within the same deadline, so the pacer wakes only when output pauses or the deadline comes. If the main thread was busy past the draw time, the next tick draws at once. Before the link has reported its first refresh, such as for the first output after the view joins a window, the view draws immediately.

The core decides when the picture changes on its own, so every platform blinks alike. Each frame passes `RowBuilder` the time it shows, which is the refresh the display link last ticked for, or now once that has passed. The drawing carries the opacity of blinking text at that time, leaves out a cursor its blink hides, and says in `nextDraw` when the picture next changes. That's the frame's own time while blinking text fades, the start of the next fade while it's fully shown or hidden, or the cursor's next switch. Reduce Motion holds blinking text shown, and a cursor blinks only while it takes typing and nothing holds it steady. A keystroke or a move shows it and starts its cycle again, and so does a blank frame or anything that starts the builder over, such as a resize or another terminal.

The pacer owns the view's only display link and runs it only while something needs ticks. Output needs them until the first refresh after it arrives, which keeps the grid current. Once `nextDraw` comes, every tick draws until a drawing says the picture next changes later, so a fade or a switch ends only on a frame that drew, and a frame that couldn't draw, such as one with no drawable, draws on the next tick. A fade takes ticks at 30 to 60 Hz because an opacity fade looks smooth at 60 Hz. A cursor's switch takes one. Between them a lenient dispatch timer sleeps until the next `nextDraw`, or until held synchronized output must show. `SynchronizedOutputGate` holds output from the start of synchronized output until it ends, or for at most a second after the first update it held, and the pacer's timer releases it then. A view that's idle, hidden or outside a window has no running link or timer and draws nothing.

Changes the user or the app makes, such as resizing, scrolling, selecting, focus or a theme, draw on MetalKit's next display pass without the pacer. So does each step of a blink, which a tick requests.

## Row buffers

ThrushCore decides what each row draws, so every renderer draws the same picture. Each frame, the view asks its viewport to draw at the canvas's size, and the viewport passes its `RowBuilder` the rows that show, the selection, the URLs found in them and the link a reader engages. `RowBuilder` turns those, the grid metrics and the theme into a `Drawing`, with a quad for each background, glyph or line in device pixels. A quad's paint is a position in the color table or a direct color the program set, and its material says whether it fills, samples a glyph or draws a curly or dotted underline. A row's quads depend on its generation, its drawn width, its selected columns and its links, so rows that match share one id, and a drawing carries a row's quads only the first time its id appears. Glyphs take numbers in the order the builder first meets them, and a drawing lists the ones that are new, so a renderer rasterizes each into its atlas once. Most glyphs are one character, so the builder finds their number by the character and its face, reading the cell where the screen stores it, and builds a glyph's text only the first time it meets it. Past a row's stored cells every column is blank in the default style and draws nothing, so the builder stops there unless the selection reaches the row.

The renderer keeps one Metal buffer for each row id. Moving the cursor, fading blinking text or switching the cursor's blink builds no row. The cursor's few quads travel with its draw call rather than in a buffer, and its blink only skips that call, so those frames allocate no buffer either. Whenever the renderer drops what it kept, such as when the atlas fills a page and starts a new one, the canvas changes size, a frame has nothing to draw or encoding fails, it says it started over. It stops saying so only once it keeps a whole drawing, and until then the view starts the viewport's builder over before each drawing, so that frame numbers its glyphs and builds its rows again.

## In the browser

The browser view draws the same drawing with WebGL2. Its renderer keeps a buffer for each row id while the core keeps the row, and its shader does what the Metal one does, so a browser shows the frame a Mac shows for the same screen. It measures its font in a canvas the way Core Text measures the Mac's and hands those numbers to the core, which lays out the grid. Thrush ships no font, so the view draws with the app's font family. Its default is `ui-monospace`, which Safari draws with the Mac's monospaced system font, and Chrome, which doesn't know that name, draws with SF Mono where it's installed and Menlo where it isn't. A web font that finishes loading later is measured again. Bold text takes the font's semibold, at 571 on its weight axis, because that's the face Core Text's bold trait picks. The atlas draws each glyph where Core Text draws it on a 2× display, centered in its tile and rounded down to the half pixel, with plain coverage and no smoothing, as the Mac's atlas holds it. The view draws in the next animation frame after output, input, a scroll or a theme change, and the core says when blinking or held synchronized output next changes the view, so a still terminal draws nothing. When the browser loses the WebGL context, the view draws again once it's restored, with a new renderer and atlas. [Testing Thrush](testing.md#integration-tests) shows how every frame is compared with the Mac's.

## Box-drawing characters

Box-drawing characters are the lines and corners from U+2500 to U+257F, the partial blocks, shades and quadrants of the block elements from U+2580 to U+259F, and the braille patterns from U+2800 to U+28FF. Programs build boxes, rules, bars, bands, sparklines and graphs from them. A font draws each one inside its own glyph, which can stop short of the cell's edge or of the row's height, so a run of them shows seams, and a font without braille leaves it to a fallback face whose dots don't line up with the cell. ThrushCore's `BoxDrawing` turns each into fills and strokes in the pixels of the cell it fills instead, and the renderer rasterizes those into its atlas. The atlas keeps one tile for each character, cell width and row height, because snapping makes neighboring columns differ by a pixel.

- **Lines** run from the cell's center to the middle of each edge they reach, so they meet the same line in the next cell or row exactly. A line that stops in the cell, like ╻, stops at the same middle the half blocks use, so a bar of ╻, ┃ and ╹ ends level with a band of ▄, █ and ▀. A light line is as wide as the font's own `│`, rounded to whole pixels, which is 2 px at 13 pt on a 2× Mac and 3 px on a 3× iPhone. A heavy line is twice as wide. A double line is two light strokes with a light stroke's gap between them, and where double lines meet, each stroke turns into the next so corners and junctions stay open.
- **Dashed lines** split the cell into two, three or four dashes with half a gap at each end, so the dashes keep one rhythm across cells.
- **Rounded corners** are quarter circles that meet their lines at the cell's edges, and **diagonals** run from corner to corner.
- **Blocks** fill their eighths or quadrants of the cell to the pixel, so ▀ and ▄ or ▌ and ▐ together fill it exactly. Shades fill the cell at a quarter, half or three quarters of the text's strength.
- **Braille** sets its eight dots on a 2 × 4 grid. Each dot is a whole-pixel square about half as tall as its quarter of the row, and never so wide that a cell's two columns touch. It sits at the center of its quarter of the row and its half of the cell, rounded to the pixel, so the dots keep one spacing to within a pixel from cell to cell and row to row, and a graph like btop's reads as one even field of dots. That's 4 px dots at 13 pt on a 2× Mac and 7 px on a 3× iPhone.

Bold and italic leave them unchanged. Under a block cursor they draw in the cursor's ink like any other glyph.
