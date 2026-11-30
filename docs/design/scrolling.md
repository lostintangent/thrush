# Scrolling

Thrush scrolls the same way on Mac and iPhone. The view is a window onto the terminal's lines: history above the screen. The person moves it, the program changes what's under it, and the device changes its size or covers part of it. Every case below is one of those causes written with three nouns and four verbs. The iPhone keyboard is one of them. It covers the bottom of the canvas and never changes the grid.

## 1. Scenarios

What the person sees, grouped by who causes the scroll.

### The person

| Scenario | What the person sees |
| --- | --- |
| Swipe and glide on iPhone | The text tracks the finger point for point and glides to a stop. Latest appears once the view is more than half a row from live. Letting go closer than that settles back to live. |
| Trackpad or mouse wheel | The same, from the device's own deltas, on Mac and on iPhone with a pointer. |
| Scroller or scroll indicator | Dragging it moves through history the same way. |
| Tapping the status bar on iPhone | The oldest line in history, as in any iOS scroll view. A full-screen program ignores it. |
| Shift-Page Up or Shift-Page Down on Mac | A page of history. A page is the screen less a row, so the line at the edge stays in view. |
| Scrolling back over the screen with the keyboard up | The rows the screen's rise pushed off the top come back. Once the cursor sits more than half a row under the keyboard, Latest shows and output leaves the view still. |
| Latest | Back to live, with the cursor in view. |
| Typing or pasting while reading or during a glide | The glide stops, the view returns to live and the input reaches the program. |
| A swipe, wheel or trackpad in a full-screen program | The program scrolls one row per row of travel. A swipe's glide keeps scrolling it. The view doesn't move. |
| Shift with a wheel or swipe while a program reports the mouse | History moves instead of the program. Each swipe or trackpad gesture picks history or the program when it begins and keeps it to its end. |
| VoiceOver's three-finger scroll | A page through history, and VoiceOver reads its first line. A full-screen program gets the page and VoiceOver reads its first line once it redraws. |
| A touch during a glide | The glide stops without clicking. |
| Dragging a selection | The selection extends to the cell under the finger or pointer. The view doesn't scroll at its edges on either platform. |

### The program

| Scenario | What the person sees |
| --- | --- |
| Output at live | The cursor stays above the keyboard. The view moves only when the cursor would leave the uncovered part. Output below the cursor on the normal screen, such as a prompt's border and footer, stays in view with it. |
| Output while reading | Nothing on screen moves. Latest stays. |
| Output while the person scrolls | The text stays under the finger, the glide or the trackpad, even within half a row of live. |
| History reaches its 1,000-row cap while reading | The line at the top stays put until it is evicted itself, and then the view rests on the oldest line. |
| A completion list at live | zsh draws its list under the prompt. The view rises to show the list's last row above the keyboard, as long as the prompt still shows. |
| Clearing the screen at live | The cursor goes to the top and the view follows it down, so the prompt sits at the top of the canvas. A cleared screen never rises. |
| Clearing the scrollback while reading | With no history left, the view is live. |
| Entering a full-screen program | There's no history to read, so the view is live. |
| Leaving a full-screen program | The shell's screen and history return, and the view is live. |
| The cursor moving without output | At live, the view follows it the same way as output. |
| A replay after reconnecting | A reader's line stays put if the replay still holds it. At live, the view follows the cursor. |
| Mouse reporting turning on or off | Swipes start or stop going to the program. |
| The view switching to another session | The new session shows live, wherever the last one was. |

### Geometry

| Scenario | What the person sees |
| --- | --- |
| The keyboard rises | It covers the bottom of the canvas. On the keyboard's own curve, the screen rises just enough to keep the cursor above the key row. A cursor higher up stays where it is. A reader's line stays put. The grid keeps its size. |
| The keyboard hides | The screen settles back on the same curve, with no empty band and no Latest. A reader's line stays put. |
| The keyboard changes height | Predictions, emoji, dictation or another keyboard move it the same way as rising or hiding. |
| A hardware keyboard | Only the key row covers the canvas. |
| A narrow canvas or a floating keyboard | A keyboard covers the canvas's bottom at any width, such as beside a host's sidebar. A floating keyboard doesn't reach the bottom, so it covers nothing. |
| The view appearing with the keyboard up | The screen starts above the keyboard. |
| Rotation | The grid takes the new canvas. The turn shows the old grid turning, then the new grid in one change. At live the cursor stays in view, above the keyboard if it's up. A reader's line stays put. |
| A window or host layout resize | The same as rotation, without the turn. |
| The safe area changing | The canvas changes size, so it's a resize. |
| The text size changing | Dynamic Type or `fontSize` changes the row height and the grid, so it's a resize. |
| The server answering a resize | The program's frame at the new size replaces the old one in place. |

## 2. Nouns and verbs

### Nouns

- **Content.** The lines the view can show, history above the screen, each one row tall. A full-screen program has no history, so its content is the screen alone.
- **Inset.** The height at the bottom of the canvas that something covers. On iPhone that's the keyboard with its key row, or the key row alone with a hardware keyboard. On Mac it's zero. The content gets that much room below the screen, so the screen's last row can rise above the cover.
- **Position.** Where the grid's top sits in the content, in points. The **live range** is the positions that show no history and keep the cursor above the inset, along with the output below it on the normal screen. The view is **reading** once it sits more than half a row above that range, and Latest shows exactly then. Otherwise it's **live**. With no inset, reading means more than half a row of history shows. With the keyboard up, it also means scrolling back to screen rows the rise pushed off the top.

Rows move inside the grid's rectangle and are clipped at its padding, so the padding looks the same at every position.

### Verbs

- **Scroll.** The person moves the position within the content and its inset. A scroll lasts from the first movement of a finger, trackpad or wheel to the end of its glide.
- **Follow.** Live moves the position into the live range by the least distance. On the normal screen, the output below the cursor is the screen's last row that isn't blank, so a prompt's footer or a completion list stays in view, and a cleared screen never rises. A row is blank when every cell is a space with the default background, so a padded input box counts as output. The cursor wins when both can't show. A full-screen program owns its whole page, so its live range follows only the cursor, which keeps the view still while the cursor moves through the page.
- **Keep.** Reading keeps the line at the top of the canvas where it is as the content changes. When that line leaves the content, the view rests on the nearest line that remains. With no history left, the view is live.
- **Pass.** While the view is live and the program takes scrolling, the person's scroll goes to the program as rows instead of moving the position. A program takes scrolling when it draws the alternate screen or reports the mouse. Shift keeps a scroll on the position. A scroll picks one or the other when it begins and keeps it to its end.

One rule joins them. **Whenever the content or the inset changes, or the person's scroll ends, live follows and reading keeps. While the person scrolls, the view keeps.** The view never moves on its own for any other reason. Keeping during a scroll means output never pulls against a finger, and following when it ends means a pull shorter than half a row settles back to live.

### Points, not rows

| | Rows | Points |
| --- | --- | --- |
| Under the finger | The text jumps a whole row at a time while the finger and glide move smoothly | The text moves with the finger, as in every Apple scroll view |
| The inset | The keyboard isn't a whole number of rows, so live would still need a part-row lift | Points already |
| Native scroll views | Both adapters round to rows and re-sync when the native view drifts | Both report points, which the model takes as they are |
| Drawing | Unchanged | Metal draws one more row at a part-row offset, clipped at the padding |
| Hit testing | Unchanged | `cellRect` and `cell(at:)` add the same snapped offset, in one place |

The position is in points. The cost is one offset in the renderer and one in hit testing. The gain is text that moves like the rest of the system, and adapters that pass native values straight through.

### Resize

The grid depends on the canvas and the text size, never on the inset. A resize is a content change, so reading keeps its line and live follows the cursor.

A turn still holds the drawing. The old grid turns at its own scale, and the new grid commits with its first frame, so no frame stretches text or shows the old grid in the new canvas. The hold no longer waits for the keyboard, because the keyboard can't change the grid. Follow and keep place the held rows, the same as any other display.

## 3. Mapping

| Scenario | As verbs |
| --- | --- |
| Swipe, glide, trackpad, wheel or scroller, on either platform | Scroll. |
| Letting go, or a glide ending | The scroll ends, so live follows and reading keeps. |
| Tapping the status bar | Scroll to the content's top. While the view passes, nothing. |
| Page keys, VoiceOver page | Scroll by a page. |
| Scrolling back over the screen with the keyboard up | Scroll. Past half a row above the live range, the view is reading. |
| Latest | Follow. |
| Typing or pasting while reading or gliding | Follow, which ends the glide, then send. |
| Swipe, wheel or page in a full-screen program | Pass. |
| Shift with a wheel or swipe while a program reports the mouse | Scroll. |
| Dragging a selection past an edge | Scroll, once it's built. Nothing does it today on either platform. |
| Output at live, the cursor moving | The content changes, and live follows. |
| A completion list | The content changes, and live follows its last row. |
| Output while reading | The content changes, and reading keeps. |
| Output while the person scrolls | The content changes, and the view keeps. |
| History reaching its cap | The content changes, and reading keeps until its line is evicted. |
| Clearing the screen | The content changes, and live follows the cursor to the top. |
| Clearing the scrollback, entering a full-screen program | The content changes, and keep finds no history, so the view is live and follows. |
| Leaving a full-screen program | The content changes, and live follows. |
| A replay | The content changes. Reading keeps its line by its text, and live follows. |
| The keyboard rising, hiding or changing height, a hardware keyboard, a narrow canvas, a floating keyboard, the view appearing with the keyboard up | The inset changes. Live follows and reading keeps. |
| Rotation, a resize, the safe area, the text size, the server's answer | The content changes. Live follows and reading keeps. |
| Switching to another session | The content changes to a session that starts live, so the view follows. |

## 4. Code

### `Viewport` owns the model

`Viewport` holds the three nouns, and each verb is one method. It's plain Swift with no UIKit, AppKit or Metal, so every row of the mapping is a unit test that runs on both platforms.

```swift
struct Viewport {
    private(set) var source: Terminal.Snapshot?   // The content.
    private(set) var inset: Double
    private(set) var position: Double             // Points from the content's top.
    var liveRange: ClosedRange<Double>
    var isReading: Bool                           // Latest shows exactly while this is true.
    var lift: Double                              // How far the position sits below the screen's top.

    mutating func layout(height: Double, rowHeight: Double, padding: Double)   // The canvas or text size changes.
    mutating func setInset(_ inset: Double)
    mutating func display(_ next: Terminal.Snapshot)                           // The content changes.
    mutating func beginScroll(shift: Bool)        // Picks scroll or pass.
    mutating func scroll(to position: Double)
    mutating func scroll(by points: Double)
    mutating func pass(_ points: Double) -> Int   // Whole rows for the program. The remainder waits.
    mutating func endScroll()
    mutating func follow()
}
```

Each change first asks whether the view was reading, then applies the change, then follows or keeps. Selection stays where it is today, in absolute rows.

### The platforms turn native events into verbs

- **iPhone, `PhoneHistoryScrollView`.**
  - A pan or a pointer's scroll begins a scroll, and its end or its glide's end ends it. While it scrolls, the native scroll view's offset becomes `scroll(to:)`. While it passes, the native extent is endless and the offset's travel becomes `pass`. Only a scroll in progress moves the position, so UIKit's own offset changes during layout never do.
  - When the model moves the position, the adapter sets the native offset with `setContentOffset(_:animated: false)`, which also ends a glide.
  - The status bar tap scrolls the native view to its top, and the adapter declines it while the view passes. VoiceOver pages become `scroll(by:)`.
  - The inset is the keyboard frame's overlap with the canvas's bottom, at any width. The frame comes from `keyboardWillChangeFrame` in canvas coordinates and includes the key row, so its top is the cover's top. A frame that doesn't reach the canvas's bottom covers nothing. The canvas sets the inset inside the keyboard's own animation, with its duration and curve. During a turn, it takes the keyboard's final frame when the turn ends. When the canvas joins a window, it reads the keyboard layout guide's frame, because no notification arrives for a keyboard that's already up.
  - The adapter sets the native content size, inset and offset from the model. Every layout pass places Latest at the trailing edge, 8 pt above the inset or the home indicator, whichever is higher.
- **Mac, `MacTerminalInput`.**
  - A live scroll's start and end, from a trackpad, its momentum or the scroller, begin and end a scroll. A wheel event without phases is a scroll of its own. While it scrolls, the native scroll view's offset becomes `scroll(to:)`, so the clip view's own changes when the window resizes never move the position. While it passes, the wheel's travel becomes `pass`.
  - Shift-Page Up and Shift-Page Down become `scroll(by:)`. The inset is always zero.
  - Every layout pass places Latest at the trailing edge.

### Drawing the position

Metal draws the rows that cross the grid's rectangle at the position, each at its offset and one more than fit. The clip is the canvas less its padding, so while reading the extra row fills the strip under the last whole row, and at live that strip stays background. The renderer already places every row at its own offset and caches its geometry by content, so a part-row scroll rebuilds only the row that enters. The cursor, selection and links draw through the same rows, so they move together.

The offset is snapped to device pixels, `(points × scale).rounded()`, and hit testing uses the same snapped value. Glyphs are rasterized on whole pixels, so a fractional offset would make text shimmer during a glide.

On iPhone, the lift is how far the screen rises to clear the inset. The canvas applies it by moving the terminal view, not by drawing. An app can't draw each frame of the keyboard's curve in step with the keyboard, but Core Animation can move the drawing inside the keyboard's own animation. At live the drawing already holds the whole screen, so moving it uncovers nothing undrawn. The lift rests on whole pixels, because Core Animation filters a layer that sits between them.

The terminal view lifts inside a view that clips at the same top edge as Metal's clip, so rows clip at the padding at every position. A frame that changes both the lift and the drawn offset presents with the Core Animation transaction, as a turn's first frame does, so a scroll across the screen's top lands in one frame. The caret the keyboard reads, selection handles and accessibility frames take their places from the terminal's cells, so they move with the text. The history scroll view stays fixed to the canvas and maps touches through the terminal's coordinates, so a drag is never measured in a view that moves under it.

### The turn's hold

The view arms the hold's release before it publishes the new grid, so a frame that answers at once ends the hold. The hold ends before the canvas lays out the new bounds, so the history scroll view never measures the new height against the old content. When `frameWait` ends first, the view draws the frame it has at its own grid and asks for the canvas's grid again on its next layout.

### What goes

- **`PhoneCanvasController`.** The whole keyboard path: `keyboardLayoutBegan`, `keyboardMoveBegan`, `moveWithKeyboard`, `finishKeyboardMove`, `stopFollowingKeyboard`, `checkGeometry`, `keyboardMatchesGuide`, `guideSpansCanvas` and their state. The timers `keyboardWait`, `staleGuideWait`, `keyboardTask` and `settleTask` go with it. What remains is the turn's hold.
- **`CanvasView`.** `keyboardEdge`, `pinnedHeight`, `pinLowerEdge`, `unpinLowerEdge` and `guideShowsKeyboard`, because the canvas always ends at the window's bottom. `easeViewportIntoTurn` and `turnMovesViewport`, because the keyboard no longer moves the canvas during a turn. `alignHeldGrid` and the hold's keyboard flag, because follow and keep place the held rows. `insetCover`, `bottomCover`, `insetHeight` and `gridBottom`, because rows clip at the padding.
- **`TerminalMetalView` and `PhoneTerminalInput`.** `beforeKeyboardMove` and `beforeViewportResize`, which only started keyboard holds. `historyOffset` in rows becomes the position.
- **`PhoneHistoryScrollView` and `MacTerminalInput`.** Rounding offsets to rows, the half-row re-sync and the two remainders, `programRemainder` and `wheelRemainder`, which become `pass`.

### Timers that stay

- **`frameWait`, 1 s.** The turn's hold ends on the first frame at the new grid. A session that is replaying or reconnecting may never send one, and a loaded device can take a few hundred milliseconds. The wait bounds how long the old grid shows.
- **VoiceOver's page deadline, 2 s.** After a page goes to a full-screen program, VoiceOver reads the program's first line when it redraws. The deadline keeps a later, unrelated redraw from being read as that page.

No timer is left for the keyboard.

### Tests

- A `Viewport` unit test for each row of the mapping.
- Tests for the turn's hold ordering, the Mac clip view's resize, a reader's line across a resize that edits it, and the rows around a full-screen program.
- An iPhone end-to-end test that raises and hides the keyboard at a prompt on the last row, at a prompt higher up and after tall output. It checks that no resize is sent, that the cursor stays above the key row and that hiding leaves no empty band and no Latest. It fails on today's `main`.
- The keyboard cases in `PhoneRotationTests` become inset cases.
