# Scrolling

Thrush scrolls the same way on Mac and iPhone. The view is a window onto the terminal's lines: history above the screen. The person moves it, the program changes what's under it, and the device changes its size or covers part of it. Every case below is one of those causes written with four nouns, two verbs and one rule. The iPhone keyboard is one of them. It covers the bottom of the canvas, and the grid fits the canvas above it.

## 1. Scenarios

What the person sees, grouped by who causes the scroll.

### The person

| Scenario | What the person sees |
| --- | --- |
| Swipe and glide on iPhone | The text tracks the finger pixel for pixel and glides to a stop. Latest appears once the view is more than half a row from the latest. A release closer than that glides back to the latest on the same curve. |
| Trackpad or mouse wheel | The same, from the device's own deltas, on Mac and on iPhone with a pointer. |
| Scroller or scroll indicator | Dragging it moves through history the same way. |
| Tapping the status bar on iPhone | The system's animated scroll to the oldest line in history, as in any iOS scroll view. A full-screen program ignores it. |
| Shift-Page Up or Shift-Page Down on a hardware keyboard | A page of history. A page is the uncovered rows less one, so the line at the edge stays in view. |
| Latest | The system's animated scroll back to the latest, with the cursor in view. Output that arrives during it is in view when it ends. With Reduce Motion on, it jumps. |
| Typing or pasting away from the latest, while gliding or during Latest's animation | The view jumps to the latest and the input reaches the program at once. |
| A swipe, wheel or trackpad in a full-screen program | The program scrolls one row per row of travel, with the keyboard up or down, and a swipe's glide keeps scrolling it. The view doesn't move. |
| Shift with a wheel or swipe while a program reports the mouse | History moves instead of the program. Each swipe or trackpad gesture picks history or the program when it begins and keeps it to its end. |
| VoiceOver's three-finger scroll | A page through history, and VoiceOver reads its first line. A full-screen program gets the page and VoiceOver reads its first line once it redraws. |
| A touch during a glide or an animated scroll | It stops without clicking, and the finger takes over. |
| Dragging a selection | The selection extends to the cell under the finger or pointer, by whole words or lines after a double or triple click, by cell either side of a long-pressed word, and stays on its text as output moves it. The view doesn't scroll at its edges on either platform. |

### The program

| Scenario | What the person sees |
| --- | --- |
| Output at the latest | The whole screen shows, above the keyboard when it's up. So a prompt's border and footer, or a coding agent's input box and footer, stay in view with the cursor. |
| A program that hides its cursor and moves it while it draws | The view stays still, because the whole screen shows wherever the cursor is. Copilot CLI's cursor flipping between two rows and btop's moving between rows 0 and 16 move nothing. |
| Output away from the latest | Nothing on screen moves. Latest stays. |
| Output while the person scrolls | The text stays under the finger, the glide or the trackpad, even within half a row of the latest. |
| History reaches its 1,000-row cap away from the latest | The line at the top stays put until it is evicted itself, and then the view rests on the oldest line. |
| A completion list at the latest | zsh draws its list under the prompt, within the grid, so it shows above the keyboard. |
| Clearing the screen at the latest | The screen empties with the prompt on its top row, at the top of the canvas. The view doesn't move. |
| A program clearing history away from the latest, as `clear` does | With no history left, the view goes to the latest. |
| Entering a full-screen program | There's no history to read, so the view goes to the latest. The program lays out its page for the rows above the keyboard, so its first lines and its footer both show. |
| Leaving a full-screen program | The shell's screen and history return, and the view goes to the latest. |
| The cursor moving without output | At the latest, the whole screen shows, so nothing moves. While a resize waits for the server's answer, the view follows the cursor, as [Resize](#resize) explains. |
| A replay after reconnecting | The person's line stays put if the replay still holds it. At the latest, the view stays there. |
| Mouse reporting turning on or off | Swipes start or stop going to the program. |
| The view switching to another session | The new session shows the latest, wherever the last one was. |

### Geometry

| Scenario | What the person sees |
| --- | --- |
| The keyboard rises | The grid gives up the rows the keyboard covers, in one resize sent as the keyboard starts to move. On the keyboard's own curve, the screen rises by the rows the shorter grid sends to history, so the cursor's row ends just above the key row and the rows below the cursor go under the keyboard. When the server answers, the screen is already where the new grid puts it, so nothing moves. A full-screen program then redraws its page for the rows above the keyboard. A screen whose cursor sits higher stays where it is. Away from the latest, the person's line stays put. The columns never change. |
| The keyboard hides | The grid takes the rows back, in one resize sent as the keyboard starts to hide. On the same curve, the screen settles back with the rows the rise sent to history above it, already drawn, so there's no empty band and no Latest. A full-screen program shows its page with blank rows below until it redraws. Away from the latest, the person's line stays put. |
| The keyboard changes height | Predictions, emoji, dictation or another keyboard resize the grid the same way, one resize per change, and none when the rows that fit stay the same. |
| A hardware keyboard | Only the key row covers the canvas, so the grid gives up the key row's rows, in one resize sent as the key row starts to move. The screen rides the key row as it comes and goes, the same way it rides the keyboard. |
| A narrow canvas or a floating keyboard | A keyboard covers the canvas's bottom at any width, such as beside an app's sidebar. A floating keyboard doesn't reach the bottom, so it covers nothing and changes no grid. |
| The view appearing with the keyboard up | The first grid already fits above the keyboard. |
| Rotation | The grid takes the new canvas above the keyboard, in one resize, with at most one more for the rows before it, when UIKit changes the keyboard's height just before the turn, and one after it, when UIKit hides the keyboard for the turn and shows it again. The turn shows the old grid turning, then the new grid in one change. At the latest the cursor stays in view, above the keyboard if it's up. Away from it, the person's line stays put. |
| A window or app layout resize | The same as rotation, without the turn. |
| The safe area changing | The canvas changes size, so it's a resize. |
| The text size changing | Dynamic Type or `fontSize` changes the row height and the grid, so it's a resize. |
| The server answering a resize | The program's frame at the new size replaces the old one in place. Until it arrives, the view shows the old grid where the new one will put its rows. |

## 2. Nouns, verbs and the rule

### Nouns

- **Content.** The lines the view can show, each one row tall: history, then the screen. A full-screen program has no history, so its content is its screen.
- **Inset.** The height at the bottom of the canvas that something covers. On iPhone that's the keyboard with its key row, or the key row alone with a hardware keyboard. In a browser on a touch screen it's the key row and the page below it, which the keyboard covers. On Mac it's zero. The grid is the rows that fit the canvas above the inset, so the screen ends above the cover. However much the inset covers, the grid keeps a row.
- **Position.** Where the grid's top sits in the content, in device pixels.
- **Latest.** The position that shows the newest output with its cursor. The grid fits above the inset, so that's where the screen's top meets the canvas's top, and the whole screen shows. While a resize waits for the server's answer, the latest is where the new grid will put the screen's top instead, as [Resize](#resize) explains, so the answer moves nothing. The view is at the latest while it sits within half a row of it, and the Latest button shows exactly when it isn't. Away from it, more than half a row of history shows.

Rows move inside the grid's rectangle and are clipped at its padding, so the padding looks the same at every position.

### Verbs

- **Scroll.** The only thing the person does. A scroll moves the position within the content. It lasts from the first movement of a finger, trackpad or wheel to the end of its glide or animation, and a touch during a glide joins it. A wheel event without phases, a page key and a VoiceOver page are each a whole scroll that begins, moves and ends at once, so it settles by the same half-row rule. Every scroll ends: when its gesture ends or is cancelled, and when the view leaves its window or the window closes, the app goes to the background, the view switches sessions, a turn begins or the program switches screens or resets the terminal. Typing and Latest are scrolls to the latest.
- **Pass.** The one decision a scroll makes: does it move the view or go to the program? While the program takes scrolling, a scroll that begins at the latest goes to the program as rows, because the whole screen already shows there, with the keyboard up or down. A program takes scrolling when it draws the alternate screen or reports the mouse and the session takes input. Shift keeps a scroll on the position, through history too, and so does a scroll that begins in history. A scroll picks one or the other when it begins and keeps it to its end, so a glide never spills from the view into the program. When the program stops taking scrolling, the rest of a pass goes nowhere.

### The rule

**When anything other than a scroll changes, the view stays at the latest if it was there, and otherwise holds your place.** The content, the canvas and the inset change. Only the person scrolls. The view never moves on its own for any other reason. Five details make the rule exact.

1. **At the latest the whole screen shows.** The grid fits above the inset, so a prompt's footer, a completion list and a coding agent's input box and footer stay in view, and the cursor can't leave it. So Vim's view holds still while its cursor moves, and a hidden cursor hopping between rows, as in Copilot CLI and btop, never moves the view. The one exception is the wait for a resize's answer, when the latest follows the cursor, because a shorter grid keeps the rows that end at it.
2. **A scroll holds its place from its start to its end.** That includes the glide and Latest's animation, even within half a row of the latest, so output never pulls against a finger. The rule runs again when the scroll ends, so a release within half a row of the latest settles there.
3. **Your place is the line at the canvas's top.** A line is its text, which rises into history as output arrives, and the view moves with it. A full-screen program's page always fits, so there's no place to hold on it. After a resize or a replay, the line is found again by its text. When it's gone, the view rests on the nearest line that remains.
4. **Some changes remove your place, so the view goes to the latest.** The program switching screens or resetting the terminal replaces the content, and it ends any scroll and the selection. Switching sessions and a program clearing history do the same.
5. **Typing is a scroll to the latest, not a change.** It ends any glide or Latest's animation and jumps to the latest before the keystroke is sent. Latest is an animated scroll that ends the same way.

### Pixels, not rows

| | Rows | Pixels |
| --- | --- | --- |
| Under the finger | The text jumps a whole row at a time while the finger and glide move smoothly | The text moves with the finger, as in every Apple scroll view |
| Native scroll views | Both adapters round to rows and re-sync when the native view drifts | Both report points, which the adapters scale to pixels and pass straight through |
| Drawing | Unchanged | Metal draws the rows that cross the canvas less its padding, shifted up by the part |
| Hit testing | Unchanged | `cellRect` and `cell(at:)` add the same part, in one place |

The position is in device pixels, the finest step the screen shows. A row is a whole number of pixels, so the arithmetic is exact, and the drawing and hit testing land on whole pixels, where glyphs are rasterized. The cost is the part, in the renderer and in hit testing. The gain is text that moves like the rest of the system, and adapters that pass native values straight through.

### Resize

The grid depends on the canvas, the text size and the inset. It's the rows and columns that fit the canvas above the inset, so the keyboard changes only its rows. A resize is a content change, so the rule holds your line, or at the latest keeps the cursor in view.

The view sends a resize when its layout measures a new grid, and the session sends only a grid that's still the one measured, so a burst of layouts sends one. Inside the keyboard's animation the guide already has the keyboard's destination, so each keyboard change sends one resize, for the size the keyboard settles at, as it starts to move. The round trip runs while the keyboard moves, and nothing waits for it to settle.

The grid changes when the server's answer arrives, at the point in the output where the program's terminal resized, as [the protocol](../protocol.md#resize) describes. Until then the latest puts the old grid where the new grid will put its rows, the same way on both screens, so the answer moves nothing. That's the wait. The view can't copy the core's rule for where the rows go, or the two could drift apart and the answer would move pixels. So ThrushCore's [Resize.swift](../../Sources/ThrushCore/Screen/Resize.swift) has one function, `rowsIntoHistory(resizingTo:)` on the snapshot, that says how many rows a grid of a given height moves from the screen into history, or back out when it's negative. The core's resize moves its rows by it, and the wait puts the latest that many rows from the screen's top.

- **A shorter grid** keeps the rows that end at the cursor's row, or the top rows when the cursor sits higher. The rows above them go to history, or off a full-screen program's page. So at the shell the screen rises on the keyboard's curve by whole rows, as many as the shorter grid sends to history, and the cursor's row ends just above the key row. Rows below the cursor that the shorter grid can't hold, such as a footer, go under the keyboard, because the resize drops them. A full-screen program shows the rows its shorter grid keeps until it redraws.
- **A taller grid** pulls rows of history back above a cursor on the bottom row, and adds blank rows below otherwise. So at the shell the screen lowers on the keyboard's curve with the pulled rows above it, already drawn, as [the lift](#the-lift) explains. A full-screen program has no history, and the rows a shorter grid cut or its page scrolled off don't come back, so its page stays put with blank rows below until it redraws.

The new grid's first frame and the lift that goes with it present in the same Core Animation transaction, so when only the rows change, the answer changes no pixel. Every keyboard change is one of those. When the columns change too, as in a turn, the core reflows the rows after it moves them, so the new grid can show a line in another row. UIKit's animations are additive, so at the shell an answer that lands while the keyboard moves changes the lift's model value and the frame together, and the screen stays on the keyboard's curve. An answer that would lower the lift while the keyboard still moves it, as a full-screen program's shorter page does because it has no history above it, waits for the curve's end, then shows with its new lift in one transaction. Otherwise the keyboard's additive animation would pull the shorter page down and leave a blank band above it. A later frame takes its place while it waits, and starting a scroll, going to the background, leaving the window or `liftWait` ends the wait early, while a turn carries it into the turn's hold. The wait follows the cursor, because the shorter grid keeps the rows that end where the cursor is when the answer arrives. A server that never answers leaves the view in the wait's place, which still shows the cursor. On Mac the drawing doesn't lift, so while a shorter grid waits, the old grid shows from its top.

A turn still holds the drawing, and so does folding or unfolding the phone, which UIKit animates the same way without rotating. The old grid turns at its own scale, and the new grid commits with its frame when the turn ends, so no frame stretches text or shows the old grid in the new canvas. The turn publishes the grid it ends at, the grid that fits above the keyboard in the new canvas, as soon as the view can know it, and sends one resize. With the keyboard down, the canvas has its new size in the turn's animation, 12 to 25 ms in, so the turn publishes there and the round trip runs during the turn. With the keyboard up, the guide only settles near the end, as [the inset](#the-inset) explains, so the turn publishes when it ends. A turn ends at its completion or once its duration, 0.3 s, has passed, whichever comes first, because a busy keyboard process can hold the completion back for seconds. A host can also animate its own layout through the turn, frame by frame, so a canvas that filled its window passes through sizes between the two orientations, sometimes past the turn's end. Such a turn publishes once the canvas fills the window again, so the program never gets a width the canvas only passed through. UIKit can also give the keyboard its new height a moment before the turn begins, and a layout there measures the old canvas above the new keyboard, so that turn sends one resize with the same columns first and the program redraws once more. UIKit can also hide the keyboard for the turn, leaving the key row, and slide it back in once the turn ends, so the turn publishes the grid above the key row and the keyboard's return sends one resize with the same columns, as any keyboard show does. One turn can do both, so it sends at most one resize with the same columns before its new grid and one after it. The wait places the held rows, the same as for any other resize.

### Full-screen programs with the keyboard up

The grid fits the room above the keyboard, so a full-screen program lays out its whole page there and takes every scroll, the same as with the keyboard down.

| Program | As the keyboard rises, and once it's up |
| --- | --- |
| Claude Code, Copilot CLI, Codex | The input box rides up with the keyboard and the footer goes under it. When the answer arrives the program redraws, so the conversation, the input box and the footer all show above the keyboard. |
| less, top, btop, a TUI with a footer | The cursor decides. less keeps its cursor on the bottom row, so its page rises with the keyboard and its prompt stays above the key row. A program whose cursor sits higher keeps its top, and the keyboard covers its footer. Each redraws with its header at the top and its footer above the keyboard. |
| Vim | The page stays put, or rises by whole rows when the cursor sits lower than the rows that fit. Vim redraws with its first lines, the cursor and the status line above the keyboard. |

The cost is a redraw each time the keyboard rises or hides, which a shared session's other viewers see too. The keyboard never changes the columns, so its resizes never reflow history. A row below the cursor that a shorter grid can't hold is gone unless the program draws it again, as with any terminal's resize.

## 3. Mapping

| Scenario | In the model |
| --- | --- |
| Swipe, glide, trackpad, wheel or scroller, on either platform | Scroll. |
| Letting go, or a glide ending | The scroll ends and the rule runs. On iPhone the glide's target already rests where the end leaves it. |
| Tapping the status bar | An animated scroll to the content's top. While a program takes scrolling, nothing. |
| Page keys, VoiceOver page, a wheel event without phases | A whole scroll by a page or by the wheel's travel. |
| Latest | An animated scroll that ends with `scrollToLatest()`. At the latest already, or with Reduce Motion on, `scrollToLatest()` alone. |
| Typing or pasting away from the latest, gliding or animating | `scrollToLatest()`, which ends the scroll, then send. |
| Swipe, wheel or page in a full-screen program | Pass, because the screen fits. |
| Shift with a wheel or swipe while a program reports the mouse | Scroll. |
| Dragging a selection past an edge | Scroll, once it's built. Nothing does it today on either platform. |
| Output at the latest, the cursor moving | The content changes, and the view stays at the latest, where the whole screen shows, so a moving cursor moves nothing. |
| A completion list | The content changes, and the view stays at the latest, where the list shows with the rest of the screen. |
| Output away from the latest | The content changes, and the place holds. |
| Output while the person scrolls | The content changes, and the scroll's place holds. |
| History reaching its cap | The content changes, and the place holds until its line is evicted. |
| Clearing the screen | The content changes, and the view stays at the latest, the cleared screen's top. |
| A program clearing history | The content changes and the place is gone, so the view goes to the latest. |
| Entering or leaving a full-screen program | The other screen replaces the content, so any scroll ends and the view goes to the latest from the new screen's top. |
| A replay | The content changes. The place holds by its text, or the view stays at the latest. |
| The keyboard rising, hiding or changing height, a hardware keyboard, a narrow canvas, a floating keyboard, the view appearing with the keyboard up | The inset changes, and with it the grid that fits. The view sends a resize when the rows change, and the rule runs with the wait's latest. |
| Rotation, a resize, the safe area, the text size | The canvas or the text size changes the grid that fits. The view sends a resize, and the rule runs with the wait's latest. |
| The server's answer | The content changes to the new grid, and the rule runs. At the latest nothing moves, because the wait already put the old grid there. |
| Switching to another session | Any scroll ends, and the content changes to a session that starts at the latest. |
| A cancelled gesture, the view leaving its window or the window closing, the app going to the background, a turn beginning | The scroll ends. |
| The program stopping taking scrolling during a pass | The rest of the pass goes nowhere, and the scroll ends with its gesture. |

## 4. Code

### `Viewport` owns the model

`Viewport` holds the nouns, and each change and each verb is one method that ends by applying the rule. It lives in ThrushCore, with no UIKit, AppKit or Metal, so every row of the mapping is a headless unit test and every platform shares the rule.

```swift
struct Viewport {                                 // Every length is in device pixels.
    private(set) var source: Terminal.Snapshot?   // The content.
    private(set) var inset: Int                   // The grid is the rows that fit above it.
    private(set) var position: Int                // From the content's top.
    var latest: Int                               // The screen's top, or where a waiting resize will put it.
    var isAtLatest: Bool                          // The Latest button shows exactly while this is false.
    var isOnScreen: Bool                          // The position is at or past the screen's top.
    var lift: Int                                 // How far the position sits below the drawing at rest. Zero on Mac.
    var offset: Int                               // The drawing: whole rows it shows above the screen.
    var part: Int                                 // The drawing: how far into its first row it starts, above the drawing at rest.
    var top: Int                                  // The first drawn row, in absolute rows.
    var selection: Selection?                     // In absolute rows, so it stays on its text. The view shifts it by `top`.
    func range(programTakesScrolling: Bool) -> ClosedRange<Int>      // Where a scroll can move the position: the content, or the screen.

    mutating func reset()                         // Another terminal replaces the content. The canvas and the inset stay.
    mutating func layout(height: Int, rowHeight: Int, padding: Int, inset: Int)   // The canvas, text size or inset changes, all at once.
    mutating func display(_ next: Terminal.Snapshot)                  // The content changes.
    mutating func replace(_ next: Terminal.Snapshot, keepingPreviousShell: Bool)   // A replayed terminal's content, matched by its lines' text.
    mutating func beginScroll(toward distance: Int, programTakesScrolling: Bool)   // Picks scroll or pass, or joins the scroll in progress.
    mutating func beginPass()                     // The momentum of a gesture that passed goes on to the program.
    mutating func scroll(to position: Int)
    mutating func scroll(by distance: Int)        // A whole scroll: it begins, moves and ends.
    mutating func pass(_ distance: Int) -> Int    // Whole rows for the program. The remainder waits for the next call.
    func resting(at position: Int) -> Int         // Where a scroll that stops there settles: the latest, when it's within half a row.
    mutating func endScroll()                     // Does nothing when no scroll is in progress.
    mutating func scrollToLatest()                // Typing and Latest. Ends any scroll first, then moves to the latest.
}
```

Each change first notes whether the view holds its place, because a scroll is in progress or the view is away from the latest. Then it applies the change, then the rule. The platforms tell `Viewport` only what changed: the content, the canvas, the inset, a scroll or a jump to the latest. Nothing outside it decides where the view goes. The view says whether the program takes scrolling from the session's input, the program's modes and Shift, and the model picks scroll or pass from the position and the scroll's direction. `pass` returns nothing once the program no longer takes scrolling. Selection stays where it is today, in absolute rows.

### The platforms turn native events into verbs

Each adapter turns native points into pixels with `(points × scale).rounded()` and back, so it passes native values straight through. Each passes keys to its view, which keeps Shift-Page Up and Shift-Page Down as a page of history. A page is `scrollPage(by:programTakesScrolling:)`, a `scroll(by:)` once any scroll in progress, glide included, has ended.

- **iPhone, `PhoneHistoryScrollView`.**
  - A pan, a pointer's scroll, the status bar tap and Latest begin a scroll in the direction of their first travel. A touch during a glide or an animation joins the scroll in progress, so the finger takes over where the text is. While no program takes scrolling, or while one does and the person is reading history, the native extent is the content, and the native offset becomes `scroll(to:)`. The native content height is the latest plus the scroll view's height, with no content inset, so the largest offset is the latest and a short screen after `clear` can't scroll into blank rows. While a program takes scrolling and the position is on the screen, the native extent is endless, so every gesture's travel reaches the adapter. The extent changes only between scrolls, so mouse reporting turning on mid-swipe waits for the swipe's end, and a scroll down that reaches the screen passes from the next swipe. A scroll moves the position by that travel and stops at the range's edges. `scrollViewWillEndDragging` aims its glide no further than the edge, and a glide that reaches the edge anyway stops there and ends the scroll, so a still view never holds a glide that would swallow the next tap or join the next swipe. A pass sends the travel as `pass`, with the cell under the pan for a program that reports the mouse. Only a scroll in progress moves the position, so UIKit's own offset changes during layout never do.
  - `scrollViewWillEndDragging` sets the glide's target to `resting(at:)`, so a release within half a row of the latest glides there on UIKit's own curve. A glide that gets within half a row of the latest it aimed at, or past it as output adds to the history, ends with `scrollToLatest()`, so output that arrived during it is in view. Output that drops the oldest history moves that aim up with the place. A glide that a touch or the system stops short ends where it stopped, and output during any other glide is caught by the rule when it ends.
  - The scroll ends at `scrollViewDidEndDragging` without a glide, `scrollViewDidEndDecelerating`, `scrollViewDidEndScrollingAnimation`, `scrollViewDidScrollToTop` or the pan's cancellation. It also ends when the view leaves its window, at `UIApplication.didEnterBackgroundNotification`, when the view switches sessions, when a turn begins and when the program switches screens, and each of those stops the native motion. UIKit skips the end of an animation that's already at its target, so the adapter never starts one there.
  - The status bar tap is UIKit's `scrollsToTop`, declined in `scrollViewShouldScrollToTop` while a program takes scrolling. Latest is `setContentOffset(_:animated: true)` to the latest, and ends with `scrollToLatest()`, so output that arrived during the animation is in view. During an animation the native offset leads, and output never interrupts it. A VoiceOver page is `scrollPage(by:programTakesScrolling:)`, which returns the wheel steps that send it to a program that takes scrolling, at the middle of its screen. VoiceOver then reads `firstLineOnCanvas()`, the first line with text as its line elements read it, or Latest output at the latest.
  - When the model moves the position outside a scroll, the adapter sets the native offset with `setContentOffset(_:animated: false)`, which also stops a glide or an animation. When the rule moves it during a drag or glide, because output rose under the place, the adapter moves the native offset by the same distance.
  - Latest and the scroll indicator's bottom inset follow the inset on Auto Layout, so they ride the keyboard's curve. Latest sits at the trailing edge, 8 pt above the inset or the home indicator, whichever is higher.
- **Mac, `MacTerminalInput`.**
  - `NSScrollView`'s live scroll, from a trackpad and its momentum or the scroller's knob, begins and ends a scroll. AppKit sends no live scroll for a wheel event without phases or a click in the scroller's track, so a clip view change outside a live scroll is a whole scroll of its own. The adapter ignores the clip view's changes while it resizes or syncs the scroll view, so a window resize never moves the position, and after each resize it puts the clip view back at the position, which a resize that returns before the next layout would otherwise leave where AppKit clamped it. While a scroll passes, the wheel's travel becomes `pass`.
  - A trackpad gesture often begins with no travel, so the adapter holds its began event until the first travel picks scroll or pass, then hands it to the scroll view with that travel when the gesture scrolls. The gesture's momentum keeps its pick. Momentum after a pass begins one with `beginPass()`, and momentum after a scroll joins the scroll view's live scroll, so a flick never splits between history and the program.
  - The clip view follows the position, during a scroll too, so output that drops the oldest history under a scroll leaves the clip view on the same line. Only an animation toward where a scroll rests moves it on its own, and that animation stops when its scroll ends, so no animation outlives its scroll.
  - A live scroll that ends within half a row of the latest animates the short distance to `resting(at:)`. The Latest button animates there the same way. Both end with `scrollToLatest()`, so output that arrived during the animation is in view, and both jump with Reduce Motion on.
  - The scroll view's line scroll is one row, so a wheel click moves a row as it does in other terminals. The inset is always zero, so the screen always fits and a program that takes scrolling gets every scroll.
  - Latest sits at the trailing edge on Auto Layout.
- **Browser, `TerminalView`.**
  - The view's own scroller carries history, with the canvas pinned to its top and a spacer as tall as the latest below it, so the scroll bar, a wheel, a trackpad and a touch scroll as they do anywhere on the page. A scroll event's offset becomes `scroll(to:)`, which begins a scroll or joins the one in progress, and `scrollend` ends it. Safari before 26.2 has no `scrollend`, so there a scroll ends once it rests for 150 ms. The scroll bar's gutter keeps its room while there's no history, so the grid doesn't change as history starts.
  - A wheel or a trackpad that begins on the screen while the program takes scrolling passes. The view cancels its wheel events, and their travel becomes `pass`, sent as wheel steps at the cell under the pointer, until the wheel rests for 150 ms and the scroll ends. Shift keeps the wheel from the program.
  - A swipe on a touch screen picks the same way at its first move across rows, and follows its first finger until a finger lifts. When it passes, the view cancels its moves, and their travel becomes `pass` at the cell where the touch began. A finger that lifts within 50 ms of its last move glides on at its speed over its last 100 ms, slowing by 0.2% a millisecond as a UIKit scroll view does, and the scroll ends once the glide nearly stops. A touch during the glide stops it and joins its scroll, and the view cancels its end, so it doesn't click. Typing and a composition stop the glide before they go to the latest.
  - The scroller follows the position whenever the view draws, unless it's within a CSS pixel already, as close as Safari places it. A scroll event at the offset the view last left or took moved nothing, so the view's own moves never begin a scroll and output under a still view never holds its place.
  - A scroll that ends within half a row of the latest scrolls smoothly the short distance to `resting(at:)`, and the end of that scroll is `scrollToLatest()`, so output that arrived during it is in view. A wheel or a press takes it over, and it jumps with Reduce Motion on. Typing goes to the latest and lets go of the selection with `prepareForInput()`.
  - A press on the scroll bar drags it, and the scroller passes the focus it takes to the view's text field, so keys still reach the program.
  - On a touch screen the visual viewport is the only source of the inset. The key row floats at its bottom, and the inset is the canvas's overlap with the row and everything below it. The visual viewport resizes once, as the keyboard lands, so the row waits for that before it shows, or a second with a hardware keyboard, and the grid changes in one resize. Where the row would leave the grid no line, it stays away and the inset stays zero. Without the row, the inset is the canvas's overlap with what the keyboard covers.
  - `reset()` keeps the viewport, and the drawing after the replay takes the new content with `replace`, so the place holds by its text as it does on the Mac and iPhone.

### The inset

The inset is the keyboard's overlap with the canvas's bottom, at any width, so a narrow or floating keyboard counts only where it covers. The key row rides on the keyboard, so the overlap includes it, and with a hardware keyboard the key row alone is the inset.

The keyboard layout guide is the only source. The inset is the canvas's height less the guide's top in the canvas's coordinates, read in the history view's layout and in the canvas's own. Measured on iOS 27.2 on two simulated iPhones, the guide is right at rest, at the view's first layout when the keyboard is already up, with a hardware keyboard where only the key row shows, and for a canvas narrower than the window, where the guide still spans the window. In a turn with the keyboard up, it passes through as many as three heights and settles 135 to 171 ms after the turn begins. A height before the last can already span the new canvas and meet the key row's top, so nothing the view can check tells it the guide has settled until the turn ends. The keyboard's frame notifications aren't a source. During a turn they report stale frames with no duration until the turn has ended, and none arrives when the view appears with the keyboard up.

The grid is the rows that fit the canvas's height less the inset, measured in the layout that reads the inset. Inside the keyboard's animation that's the grid for where the keyboard settles, so the view sends its one resize as the keyboard starts to move.

When the guide moves, UIKit lays out only the views whose subviews follow it. Latest follows it, so the history view, Latest's superview, lays out inside the keyboard's animation whenever the inset changes, and the canvas doesn't. So the history view's layout has the canvas read the guide too. Without that the canvas keeps a stale inset, so the grid never changes and the screen never lifts. Reading the guide never causes a layout.

The guide counts the key row while it's in the keyboard's window, wherever it is there, so on its own it would land the key row's 60 pt outside the keyboard's animation. When the keyboard shows, the layout inside the animation comes without the key row, and a second adds it a few milliseconds later. When it hides, the layout inside the animation stops at the key row, and the rest lands when the animation ends and the key row leaves the window. The key row comes and goes with the terminal's input as first responder. So inside the keyboard's animation, while the input is first responder and its key row isn't in the window yet, the key row counts on top of the guide. UIKit runs the hide's layout inside the input's call to resign. From there, or from the app turning the key row off, until the key row leaves the window, a guide no taller than the key row counts as no keyboard, so a layout partway through the hide, such as one that output arriving causes, keeps the screen on its way down. The whole move then lands inside the animation, and the screen rides the key row in one motion.

When the app turns the key row on over the software keyboard, UIKit puts it in the window at the keyboard's top, where the guide counts it at once, outside any animation, and then raises it above the keyboard inside the keyboard's animation. So outside an animation, while the input is first responder, a key row on the screen counts only as far as it has risen. Inside the keyboard's animation the key row is on its way and the whole guide counts, as when a software keyboard rises under the key row a hardware keyboard left at the screen's bottom. The key row's layout inside that animation has the canvas read the guide, as the next paragraph describes, so the screen rises with it. Turning the key row off has no motion. UIKit takes it out of the window at once, and the canvas reads the guide in the same turn. The drawing keeps its rows until the program answers the resize, so the lift changes at once and the screen drops in the frame the key row leaves.

A hardware keyboard shows only the key row, and its frame notifications report a keyboard 0 pt tall. As the key row shows, UIKit puts it in the window below the screen, where the guide counts it at once, outside any animation, and then moves it up inside the animation without changing the guide. As it hides, whether the input resigns or the app turns the key row off, UIKit moves it down inside the animation, and the guide drops it when it leaves the window at the end. So the guide never changes inside the animation, and nothing there lays the canvas out. Two things put the move back inside it. While the input is first responder, a guide no taller than the key row counts as no keyboard until UIKit has moved the key row onto the screen. And the key row has the canvas read the guide inside its own motion: from its layout, which UIKit runs inside the show's animation, and from the keyboard's will-change notification, which UIKit sends inside the hide's. With animations off, UIKit moves the key row onto the screen in a layout without one, and a focus partway through a hide brings it back the same way, so a layout that finds the key row on the screen, where it last saw it off, has the canvas read the guide too. The notification only says when, and the guide stays the only source. The simulator benchmark samples the keyboard, the app turning the key row off and on over it, and then the key row alone after each Core Animation commit, lays the views out again partway through each, and fails when a row leaves the key row's path or a motion sends anything but one resize before the key row starts moving.

### What the platform doesn't do for us

Each adapter turns off a native behavior only where it would fight the model.

| Behavior | Setting | Why |
| --- | --- | --- |
| Safe area insets on the scroll view | `contentInsetAdjustmentBehavior = .never` | The canvas already starts below the status bar, and its bottom runs into the home indicator's strip so lines aren't cut short there. The model's inset is the only bottom cover. |
| The keyboard resizing the canvas | Only Latest is constrained to `keyboardLayoutGuide`, never the canvas | The canvas keeps its height and the grid fits above the inset, so the drawable never changes size while the keyboard moves. |
| Status bar tap while a program takes scrolling | `scrollViewShouldScrollToTop` returns false | A full-screen program has no history to go to. Only one scroll view in a window may take the tap, so a host that keeps its own `scrollsToTop` views turns theirs off. |
| Bounce at either end | `bounces = false`, `verticalScrollElasticity = .none` | The content's ends are the oldest line and the latest. A bounce past the latest would drop the screen behind the keyboard. |
| Dismissing the keyboard by dragging | `keyboardDismissMode = .none` | A drag scrolls the terminal, and a dismissal that follows the finger would change the grid on every frame. The key row's button hides the keyboard. |
| The scroll view's own hardware keys | `allowsKeyboardScrolling = false` | Arrows and page keys belong to the program. Shift-Page Up and Shift-Page Down scroll history. |
| A pointer's button drag scrolling | The pan takes only direct touches | A button drag selects, as on Mac. Trackpad and wheel scrolling still reach the scroll view's pan, so they scroll and pass the same way a swipe does. |
| The scroll indicator while a program takes scrolling | Hidden | The extent is endless then, so it has no meaning to show. |
| Clip view changes while the Mac view resizes | Ignored | A window resize moves the clip view's bounds, and only a scroll moves the position. |
| Toolbar insets on the Mac scroll view | `automaticallyAdjustsContentInsets = false` | A window with a full-size toolbar can lay the canvas out under its toolbar before the safe area settles. AppKit's inset there would move the clip view, which reads as a scroll and leaves the reader off the latest. |
| The Mac scroll view taking clicks | `hitTest` returns only the scroller | Clicks, drags and the wheel reach the terminal, which forwards a scroll to the scroll view. |

### Drawing the position

Metal draws the rows that cross the canvas less its padding at the position, shifted up by the part. That can be two more than fit, one partly above and one partly below. The clip is the canvas less its padding, so away from the latest the extra rows fill the strips beside the whole rows, and at the latest the strip under the last row stays background. The renderer already places each row on its own and caches its geometry by content, so a part-row scroll rebuilds only the row that enters. The cursor, selection and links draw through the same rows, so they move together.

The part is in device pixels, and hit testing uses the same value. Glyphs are rasterized on whole pixels, so a fractional part would make text shimmer during a glide.

### The lift

On iPhone, Metal draws the rows at rest, and once the position passes their top the terminal view rises by the rest, the lift. The rows at rest are the screen, and while the grid is shorter than the canvas, as many of the rows the snapshot keeps above it as fit with it in the canvas. That's history, which a full-screen program doesn't have. At the latest the lift is those rows of history, so the screen's top sits at the canvas's top.

An app can't draw each frame of the keyboard's curve in step with the keyboard, but Core Animation moves a view inside the keyboard's own animation, so the screen rides the curve with no code tracking it. As the keyboard rises, the wait lifts the old grid by the rows a shorter grid sends to history, and what that uncovers at the canvas's bottom goes under the keyboard. As it hides, the wait lowers the screen onto the rows of history a taller grid pulls back, and the rows at rest already hold them. So the keyboard's motion changes only the lift. The lift uncovers only the strip below the grid's last row, which is the terminal's background whatever the lift. It rests on whole pixels, because Core Animation filters a layer that sits between them. The terminal view rises inside a view that clips at the canvas less its padding, so rows clip at the padding at every position. Selection handles live in the history view, so each one hides while the row it marks is above the padding.

There's one coordinate space, the terminal's cells. What marks text lives in the terminal view or converts from it with UIKit's `convert`, which carries the lift: Metal's rows, selection handles, a lifted link's preview, the caret the keyboard reads and VoiceOver frames. What belongs to the canvas stays outside it: the history scroll view, Latest and the key row. So a drag is never measured in a view that moves under it, and no code adds the lift by hand. The rows the lift raises past the canvas's top aren't on it, so touches, links, the selection's handles and VoiceOver reach only the rows from the first one the canvas shows, and a drag above the canvas reaches that row.

A lift that comes with new rows waits for the frame that draws them, and that frame presents with the Core Animation transaction, so both land together. That's a scroll across the top of the rows at rest, output while the person scrolls over them and history grows under it, or the server's answer to a resize. When the cursor sits on the bottom row, the answer leaves the rows at rest and the lift as they were. An answer that would lower an animating lift waits for the curve to end first, as [Resize](#resize) explains. Every other frame presents on its own once the screen shows the lift, and a lift on its own, like the keyboard's, changes at once. Until the screen shows it, while the keyboard moves the terminal view or a frame that carried a lift is still on its way, a frame presents with the transaction too, because one presented on its own could reach the screen first and show its rows beside the old lift. The view compares the lift Core Animation presents with the one it set, so as soon as the keyboard comes to rest and the last lift lands, frames present on their own again. While a lift waits for its rows, a lift on its own still moves the terminal view at once and the waiting lift by as much, so the screen rides the keyboard's curve and the frame lands where the keyboard leaves it. Selection handles and VoiceOver's frames follow it in that same transaction. A frame that presents the other way from the one before waits for the frames still on the GPU, so none of them reaches the screen after it.

### The turn's hold

The hold lasts until the turn ends, at its completion or once its duration has passed, whichever comes first, and while a canvas that filled its window waits to fill it again. Waiting for a late completion would show the old grid clipped or narrow in the new canvas until it came. A frame at the new grid that arrives during the turn waits there, and a later one replaces it, so the program's redraw after its resize replaces the resize's own frame. When the turn ends, the waiting frame commits with the new bounds. When none has arrived, the view arms the hold's release before it publishes the new grid, if it hasn't yet, so a frame that answers at once ends the hold. The history scroll view sits in the canvas beside the terminal, so it takes the canvas's new bounds in the same layout that gives the viewport its new height. When `frameWait` ends first, the view draws the frame it has at its own grid and asks for the canvas's grid at once.

While the hold draws the old grid, the wait places it, the same as for any resize. A taller grid's latest is already in the rows of history it will pull, and a shorter grid's keeps the cursor just above the key row. The viewport's `beginHold()` keeps the canvas's height, and while the hold lasts `rowsAround` grows by the rows the new canvas shows past the held grid, raised by the lift. They draw as many above the held grid as below it, and the drawable stays centered on the held grid, so they're drawn before the program answers and the prompt doesn't jump.

### What goes

- **`PhoneCanvasController`.** The whole keyboard path: `keyboardLayoutBegan`, `keyboardMoveBegan`, `moveWithKeyboard`, `finishKeyboardMove`, `stopFollowingKeyboard`, `checkGeometry`, `keyboardMatchesGuide`, `guideSpansCanvas` and their state. The timers `keyboardWait`, `staleGuideWait`, `keyboardTask` and `settleTask` go with it. What remains is the turn's hold.
- **`CanvasView`.** `keyboardEdge`, `pinnedHeight`, `pinLowerEdge`, `unpinLowerEdge` and `guideShowsKeyboard`, because the canvas always ends at the window's bottom. `easeViewportIntoTurn` and `turnMovesViewport`, because the keyboard no longer moves the canvas during a turn. `alignHeldGrid`, because the wait places the held rows and the viewport sizes the held drawing. `insetCover`, `bottomCover`, `insetHeight` and `gridBottom`, because rows clip at the padding.
- **`TerminalMetalView` and `PhoneTerminalInput`.** `beforeKeyboardMove` and `beforeViewportResize`, which only started keyboard holds. `historyOffset` in rows becomes the position.
- **`Viewport`.** The latest as a range the cursor moves within, the content's end at the last row that isn't blank, the rise that kept that row above the inset, and resting at the screen's edge, because the whole screen shows at the latest. `lowered` and its parameter, because the wait places a turn's held grid. While a program takes scrolling, the range is the latest alone, and a full-screen page needs no place of its own.
- **`PhoneHistoryScrollView` and `MacTerminalInput`.** Rounding offsets to rows, the half-row re-sync and the two remainders, `programRemainder` and `wheelRemainder`, which become `pass`. The iPhone's separate wheel recognizer goes too, because a pointer's scroll reaches the scroll view's pan and passes the same way a swipe does.

### Timers that stay

- **`frameWait`, 1 s.** When no frame at the new grid arrived during the turn, the hold ends on the first one after it. A session that is replaying or reconnecting may never send one, and a loaded device can take a few hundred milliseconds. The wait bounds how long the old grid shows. A turn also stops waiting for its canvas to fill the window `frameWait` after its completion, for a host that lays the canvas out short of the window after a turn, such as beside a sidebar.
- **`liftWait`, 1 s.** Bounds how long a frame waits for a lift curve to end, so the held frame always shows even if the curve ends without notifying the view.
- **VoiceOver's page deadline, 2 s.** After a page goes to a full-screen program, VoiceOver reads the program's first line when it redraws. The deadline keeps a later, unrelated redraw from being read as that page.

### Tests

- A ThrushCore test that `rowsIntoHistory(resizingTo:)` matches the rows the core's resize moves, for a shorter and a taller grid at the shell with the cursor on the bottom row, higher up and near the top, with history empty, partial and full, after a previous shell, and on a full-screen program's page.
- A `Viewport` unit test for each row of the mapping, including btop's hidden cursor moving between rows 0 and 16, Vim's cursor moving down the page, `clear` and short output, a stop just inside history, a keyboard taller than the canvas, a turn that changes the height and the inset together, the rows a turn draws around its held grid, the rows the lift raises past the canvas, which have no links and give a point above them the first row on it, a page through history or to a full-screen program, a pass after the program stops taking scrolling, a screen switch during a scroll, and `endScroll()` called twice. The wait has its own: a shorter grid with the cursor on the bottom row, higher up and near the top, a taller grid with the cursor on the bottom row and higher up, with and without enough history, the alternate screen, a cursor that moves during the wait, a click and link on the screen's top row while a Mac's shorter grid waits, and the answer landing at the wait's latest so nothing moves.
- Tests that a scroll across the top of the rows at rest changes the lift with the frame that draws its rows and moves selection handles with it, that the answer to a resize changes the rows and the lift in one transaction, that a frame lowering an animating lift waits until the curve ends and releases early on backgrounding, leaving the window, scrolling, reversing the keyboard, a turn or `liftWait`, and that a shell's shorter grid never waits, for the turn's hold ordering, a frame that answers during the turn waiting for its end, the turn publishing once with the keyboard up or down, and `frameWait` ending first, a turn whose completion is late ending after its duration, a turn waiting for a host's animation to land its canvas, and that wait ending `frameWait` after the completion, the keyboard moving while a lift waits for its rows, frames presenting with the transaction until the screen shows the lift, the Mac clip view during a resize and while history drops its oldest rows under a scroll, a place across a resize that edits its line, and the rows around a full-screen program.
- The simulator benchmark's capture of the keyboard showing and hiding after each Core Animation commit, under a prompt and under a footer, with the server's answer landing partway through the motion and after it, of the app turning the key row off and on over the keyboard, and then of the key row alone with a hardware keyboard connected. It fails when a row leaves the key row's path, an empty band opens above the terminal, or a motion sends anything but one resize before the key row starts moving, and expects a shrinking full-screen program's answer to show right after the lift ends.
- An iPhone end-to-end test that raises and hides the keyboard at a prompt on the last row, at a prompt higher up and after tall output, hides, shows and switches to the emoji keyboard and back over a full-screen program's page, and turns the phone both ways with the keyboard up. It checks that each change sends one resize with the same columns, that the cursor's row ends just above the key row, that the rows the rise sent to history come back when the keyboard hides, that hiding leaves no empty band and no Latest, that a turn sends one resize with new columns and at most one with the same columns on each side of it, and that a full-screen program shows its top row with the keyboard up.
- The browser view's checks scroll to the top of its history and expect the first lines there, and still through more output. They expect typing to return to the latest, and a view scrolled back to the latest to follow output, with `scrollend` and without it. On a touch screen they expect the grid to fit above the key row, or above the keyboard without it, to come back whole once focus leaves, and to keep every row where the row has no room. A wheel must scroll history and send nothing. The Viewport tests above prove Shift-Page, the snap to the latest and a program's wheel.
- The live workflows check that the grid fills the window with the keyboard down and fits above it with the keyboard up, against a Vim recording that includes the 45 × 18 grid above the keyboard. PhoneToolbarTests and PhoneRotationTests check the grid under a navigation bar and running on under the home indicator.
