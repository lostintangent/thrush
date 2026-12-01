# Scrolling

Thrush scrolls the same way on Mac and iPhone. The view is a window onto the terminal's lines: history above the screen. The person moves it, the program changes what's under it, and the device changes its size or covers part of it. Every case below is one of those causes written with four nouns, two verbs and one rule. The iPhone keyboard is one of them. It covers the bottom of the canvas and never changes the grid.

## 1. Scenarios

What the person sees, grouped by who causes the scroll.

### The person

| Scenario | What the person sees |
| --- | --- |
| Swipe and glide on iPhone | The text tracks the finger pixel for pixel and glides to a stop. Latest appears once the view is more than half a row from the latest. A release closer than that glides back to the latest on the same curve. While a program takes scrolling, a release within half a row of the screen's edge glides onto the edge the same way, so the next swipe passes. |
| Trackpad or mouse wheel | The same, from the device's own deltas, on Mac and on iPhone with a pointer. |
| Scroller or scroll indicator | Dragging it moves through history the same way. |
| Tapping the status bar on iPhone | The system's animated scroll to the oldest line in history, as in any iOS scroll view. A full-screen program ignores it. |
| Shift-Page Up or Shift-Page Down on Mac | A page of history. A page is the uncovered rows less one, so the line at the edge stays in view. |
| Scrolling over the screen with the keyboard up | The rows the screen's rise pushed off the top come back, or rows under the keyboard come up. Once the view is more than half a row from the latest, Latest shows and output leaves the view still. The same holds on both screens. |
| Latest | The system's animated scroll back to the latest, with the cursor in view. Output that arrives during it is in view when it ends. With Reduce Motion on, it jumps. |
| Typing or pasting away from the latest, while gliding or during Latest's animation | The view jumps to the latest and the input reaches the program at once. |
| A swipe, wheel or trackpad in a full-screen program | With the keyboard down, the program scrolls one row per row of travel, and a swipe's glide keeps scrolling it. The view doesn't move. |
| The same with the keyboard up | A swipe first moves the view over the program's screen and stops at its edge, glide included. A swipe that begins at that edge, toward it, scrolls the program. |
| Shift with a wheel or swipe while a program reports the mouse | History moves instead of the program. Each swipe or trackpad gesture picks history or the program when it begins and keeps it to its end. |
| VoiceOver's three-finger scroll | A page through history, and VoiceOver reads its first line. A full-screen program gets the page and VoiceOver reads its first line once it redraws. |
| A touch during a glide or an animated scroll | It stops without clicking, and the finger takes over. |
| Dragging a selection | The selection extends to the cell under the finger or pointer. The view doesn't scroll at its edges on either platform. |

### The program

| Scenario | What the person sees |
| --- | --- |
| Output at the latest | The screen's last row that isn't blank sits right above the keyboard, as long as the cursor stays in view. So a prompt's border and footer, or a coding agent's input box and footer, stay in view with the cursor. On Mac and with the keyboard down, the whole screen shows. |
| A program that hides its cursor and moves it while it draws | The view stays still while the cursor stays within the latest. Copilot CLI's cursor flipping between two rows and btop's moving between rows 0 and 16 both do. A hidden cursor still counts, so a redraw that hides it partway through can't switch rules and move the view. |
| Output away from the latest | Nothing on screen moves. Latest stays. |
| Output while the person scrolls | The text stays under the finger, the glide or the trackpad, even within half a row of the latest. |
| History reaches its 1,000-row cap away from the latest | The line at the top stays put until it is evicted itself, and then the view rests on the oldest line. |
| A completion list at the latest | zsh draws its list under the prompt. The view rises to show the list's last row above the keyboard, as long as the prompt still shows. |
| Clearing the screen at the latest | The cursor goes to the top and the view follows it down, so the prompt sits at the top of the canvas. A cleared screen never rises. |
| A program clearing history away from the latest, as `clear` does | With no history left, the view goes to the latest. |
| Entering a full-screen program | There's no history to read, so the view goes to the latest. With the keyboard up, the view starts at the page's top and rises only as far as the latest needs, so a coding agent's footer shows above the keyboard and Vim shows its first lines with the cursor. |
| Leaving a full-screen program | The shell's screen and history return, and the view goes to the latest. |
| The cursor moving without output | At the latest, the view follows it the same way as output, the least distance that keeps it in view. |
| A replay after reconnecting | The person's line stays put if the replay still holds it. At the latest, the view follows the cursor. |
| Mouse reporting turning on or off | Swipes start or stop going to the program. |
| The view switching to another session | The new session shows the latest, wherever the last one was. |

### Geometry

| Scenario | What the person sees |
| --- | --- |
| The keyboard rises | It covers the bottom of the canvas. On the keyboard's own curve, the screen rises just enough to keep its last row that isn't blank above the key row, with the cursor in view. A screen whose text ends higher up stays where it is. Away from the latest, the person's line stays put. The grid keeps its size. |
| The keyboard hides | The screen settles back on the same curve, with no empty band and no Latest. Away from the latest, the person's line stays put. |
| The keyboard changes height | Predictions, emoji, dictation or another keyboard move it the same way as rising or hiding. |
| A hardware keyboard | Only the key row covers the canvas. |
| A narrow canvas or a floating keyboard | A keyboard covers the canvas's bottom at any width, such as beside an app's sidebar. A floating keyboard doesn't reach the bottom, so it covers nothing. |
| The view appearing with the keyboard up | The screen starts above the keyboard. |
| Rotation | The grid takes the new canvas. The turn shows the old grid turning, then the new grid in one change. At the latest the cursor stays in view, above the keyboard if it's up. Away from it, the person's line stays put. |
| A window or app layout resize | The same as rotation, without the turn. |
| The safe area changing | The canvas changes size, so it's a resize. |
| The text size changing | Dynamic Type or `fontSize` changes the row height and the grid, so it's a resize. |
| The server answering a resize | The program's frame at the new size replaces the old one in place. |

## 2. Nouns, verbs and the rule

### Nouns

- **Content.** The lines the view can show, each one row tall: history, then the screen down to its last row that isn't blank, or the cursor's row if that's lower. A row is blank when every cell is a space that shows the default background, so a padded input box counts. A full-screen program has no history, so its content is its screen.
- **Inset.** The height at the bottom of the canvas that something covers. On iPhone that's the keyboard with its key row, or the key row alone with a hardware keyboard. On Mac it's zero. The content gets that much room below the screen, so the screen's last row can rise above the cover. However much the inset covers, a row's height stays uncovered, so the content's last row always shows.
- **Position.** Where the grid's top sits in the content, in device pixels.
- **Latest.** The positions that show the newest output with its cursor. That's where the content's last row sits right above the inset, or where the screen's top meets the canvas's top if the screen down to the content's end fits above the inset, so the latest never shows history. When that would hide the cursor, the cursor wins, and the latest is every position from the screen's top down that keeps the cursor in view. The view is at the latest while it sits within half a row of it, and the Latest button shows exactly when it isn't. With no inset the screen fits, so the latest shows the whole screen and being away from it means more than half a row of history shows. With the keyboard up, the view is also away from the latest when the person scrolls over the screen to rows the inset or the rise hides.

Rows move inside the grid's rectangle and are clipped at its padding, so the padding looks the same at every position.

### Verbs

- **Scroll.** The only thing the person does. A scroll moves the position within the content. It lasts from the first movement of a finger, trackpad or wheel to the end of its glide or animation, and a touch during a glide joins it. A wheel event without phases, a page key and a VoiceOver page are each a whole scroll that begins, moves and ends at once, so it settles by the same half-row rule. Every scroll ends: when its gesture ends or is cancelled, and when the view leaves its window, the app goes to the background, the view switches sessions, a turn begins or the program switches screens. Typing and Latest are scrolls to the latest.
- **Pass.** The one decision a scroll makes: does it move the view or go to the program? While the program takes scrolling, a scroll stays within the screen, and one that begins where it can't move the position its way goes to the program as rows. A program takes scrolling when it draws the alternate screen or reports the mouse and the session takes input. With the keyboard down the screen fits, so every scroll passes. With it up, a scroll first moves the view over the screen and stops at its edge. Shift keeps a scroll on the position, through history too, and so does a scroll that begins in history. A scroll picks one or the other when it begins and keeps it to its end, so a glide never spills from the view into the program. When the program stops taking scrolling, the rest of a pass goes nowhere.

### The rule

**When anything other than a scroll changes, the view stays at the latest if it was there, and otherwise holds your place.** The content, the canvas and the inset change. Only the person scrolls. The view never moves on its own for any other reason. Five details make the rule exact.

1. **Staying at the latest moves the least distance.** The content ends at the screen's last row that isn't blank, so a prompt's footer, a completion list and a coding agent's input box and footer stay in view, and a cleared screen never rises. When the cursor wins, the view stays still as the cursor moves within the latest, as a text view does. So Vim's view holds still while its cursor moves, and a hidden cursor hopping between rows, as in Copilot CLI and btop, never moves the view.
2. **A scroll holds its place from its start to its end.** That includes the glide and Latest's animation, even within half a row of the latest, so output never pulls against a finger. The rule runs again when the scroll ends, so a release within half a row of the latest settles there.
3. **Your place is the line at the canvas's top, and what a line is depends on the screen.** On the shell's screen, a line is its text, which rises into history as output arrives, and the view moves with it. A full-screen program's screen has no history, so its lines are its rows, and the view holds still while the program scrolls its own page under it. After a resize or a replay, the line is found again by its text. When it's gone, the view rests on the nearest line that remains.
4. **Some changes remove your place, so the view goes to the latest.** The program switching screens replaces the content, and it ends any scroll. Switching sessions, a program clearing history and the keyboard hiding while the view was over the rows it covered do the same.
5. **Typing is a scroll to the latest, not a change.** It ends any glide or Latest's animation and jumps to the latest before the keystroke is sent. Latest is an animated scroll that ends the same way.

### Pixels, not rows

| | Rows | Pixels |
| --- | --- | --- |
| Under the finger | The text jumps a whole row at a time while the finger and glide move smoothly | The text moves with the finger, as in every Apple scroll view |
| The inset | The keyboard isn't a whole number of rows, so the latest would still need a part-row offset | Exact |
| Native scroll views | Both adapters round to rows and re-sync when the native view drifts | Both report points, which the adapters scale to pixels and pass straight through |
| Drawing | Unchanged | Metal draws the rows that cross the canvas less its padding, at a part-row offset |
| Hit testing | Unchanged | `cellRect` and `cell(at:)` add the same offset, in one place |

The position is in device pixels, the finest step the screen shows. A row is a whole number of pixels, so the arithmetic is exact, and the drawing and hit testing land on whole pixels, where glyphs are rasterized. The cost is one offset in the renderer and one in hit testing. The gain is text that moves like the rest of the system, and adapters that pass native values straight through.

### Resize

The grid depends on the canvas and the text size, never on the inset. A resize is a content change, so the rule holds your line, or at the latest keeps the cursor in view.

A turn still holds the drawing. The old grid turns at its own scale, and the new grid commits with its first frame, so no frame stretches text or shows the old grid in the new canvas. The hold no longer waits for the keyboard, because the keyboard can't change the grid. The rule places the held rows, the same as any other display.

### Full-screen programs with the keyboard up

Without a resize, a full-screen program's page is taller than the room above the keyboard, so part of it is hidden until the person scrolls or hides the keyboard. The latest shows the bottom of the page, cursor permitting, because that's where programs put what you need while typing.

| Program | With the keyboard up |
| --- | --- |
| Claude Code, Copilot CLI, Codex | The input box and footer sit above the keyboard with the latest conversation over them. A swipe down shows the top of the page. A swipe that begins there scrolls the conversation. |
| less, btop, a TUI with a footer | The page's bottom shows. A swipe down shows the top. |
| Vim | The view stays still as the cursor moves, as a text view does, and the status line is under the keyboard until a swipe up shows it. Once the cursor is low enough for the status line to show too, the view rises in one move to show both. That move is the keyboard's height less the rows below the status line, about 19 rows in portrait at the default text size. Typing `:` moves the cursor to the command line, so it shows. |

A resize would let each program lay out for the uncovered rows instead, at the cost of a redraw every time the keyboard rises or hides, a shell's history and a shared session's other viewers reflowing to the phone's keyboard, and the keyboard path this design removes. Thrush keeps the grid on every screen. Vim's one move when its status line fits is the case that pays for it.

## 3. Mapping

| Scenario | In the model |
| --- | --- |
| Swipe, glide, trackpad, wheel or scroller, on either platform | Scroll. |
| Letting go, or a glide ending | The scroll ends and the rule runs. On iPhone the glide's target already rests where the end leaves it. |
| Tapping the status bar | An animated scroll to the content's top. While a program takes scrolling, nothing. |
| Page keys, VoiceOver page, a wheel event without phases | A whole scroll by a page or by the wheel's travel. |
| Scrolling over the screen with the keyboard up | Scroll. Past half a row from the latest either way, the view is away from it. |
| Latest | An animated scroll that ends with `scrollToLatest()`. At the latest already, or with Reduce Motion on, `scrollToLatest()` alone. |
| Typing or pasting away from the latest, gliding or animating | `scrollToLatest()`, which ends the scroll, then send. |
| Swipe, wheel or page in a full-screen program, keyboard down | Pass, because the screen fits. |
| The same with the keyboard up | Scroll within the screen, or pass when it begins at the screen's edge toward it. |
| Shift with a wheel or swipe while a program reports the mouse | Scroll. |
| Dragging a selection past an edge | Scroll, once it's built. Nothing does it today on either platform. |
| Output at the latest, the cursor moving | The content changes, and the view stays at the latest by the least distance. A cursor that stays within the latest moves nothing. |
| A completion list | The content changes, and the view stays at the latest, which now ends at the list's last row. |
| Output away from the latest | The content changes, and the place holds. |
| A full-screen program scrolling its page while the person is over it | The content changes, and the place holds the position still, because the page's lines are its rows. |
| Output while the person scrolls | The content changes, and the scroll's place holds. |
| History reaching its cap | The content changes, and the place holds until its line is evicted. |
| Clearing the screen | The content changes, and the view stays at the latest, which follows the cursor to the top. |
| A program clearing history | The content changes and the place is gone, so the view goes to the latest. |
| Entering or leaving a full-screen program | The other screen replaces the content, so any scroll ends and the view goes to the latest from the new screen's top. |
| A replay | The content changes. The place holds by its text, or the view stays at the latest. |
| The keyboard rising, hiding or changing height, a hardware keyboard, a narrow canvas, a floating keyboard, the view appearing with the keyboard up | The inset changes, and the rule runs. |
| Rotation, a resize, the safe area, the text size, the server's answer | The content changes, and the rule runs. |
| Switching to another session | Any scroll ends, and the content changes to a session that starts at the latest. |
| A cancelled gesture, the view leaving its window, the app going to the background, a turn beginning | The scroll ends. |
| The program stopping taking scrolling during a pass | The rest of the pass goes nowhere, and the scroll ends with its gesture. |

## 4. Code

### `Viewport` owns the model

`Viewport` holds the nouns, and each change and each verb is one method that ends by applying the rule. It's plain Swift with no UIKit, AppKit or Metal, so every row of the mapping is a unit test that runs on both platforms.

```swift
struct Viewport {                                 // Every length is in device pixels.
    private(set) var source: Terminal.Snapshot?   // The content.
    private(set) var inset: Int
    private(set) var lowered: Int                 // How far below the canvas's top a turn's hold draws the old grid.
    private(set) var position: Int                // From the content's top.
    var latest: ClosedRange<Int>
    var isAtLatest: Bool                          // The Latest button shows exactly while this is false.
    var isOnScreen: Bool                          // The position is at or past the screen's top.
    var lift: Int                                 // How far the position sits below the screen's top.
    var offset: Int                               // The drawing: whole rows it shows above the screen.
    var part: Int                                 // The drawing: how far into its first row it starts, above the screen's top.
    var selection: Selection?                     // In drawn rows, kept in absolute rows so it stays on its text.
    func range(programTakesScrolling: Bool) -> ClosedRange<Int>      // Where a scroll can move the position: the content, or the screen.

    mutating func reset()                         // Another terminal replaces the content. The canvas and the inset stay.
    mutating func layout(height: Int, rowHeight: Int, padding: Int, inset: Int, lowered: Int)   // The canvas, text size, inset or hold changes, all at once.
    mutating func display(_ next: Terminal.Snapshot)                  // The content changes.
    mutating func replace(_ next: Terminal.Snapshot, archivingMainScreen: Bool)   // A replayed terminal's content, matched by its lines' text.
    mutating func beginScroll(toward distance: Int, programTakesScrolling: Bool)   // Picks scroll or pass, or joins the scroll in progress.
    mutating func beginPass()                     // The momentum of a gesture that passed goes on to the program.
    mutating func scroll(to position: Int)
    mutating func scroll(by distance: Int)        // A whole scroll: it begins, moves and ends.
    mutating func pass(_ distance: Int) -> Int    // Whole rows for the program. The remainder waits for the next call.
    func resting(at position: Int) -> Int         // Where a scroll that stops there settles: the latest, or the screen's edge for one over it.
    mutating func endScroll()                     // Does nothing when no scroll is in progress.
    mutating func scrollToLatest()                // Typing and Latest. Ends any scroll first, then moves the least distance into the latest.
}
```

Each change first notes whether the view holds its place, because a scroll is in progress or the view is away from the latest. Then it applies the change, then the rule. The platforms tell `Viewport` only what changed: the content, the canvas, the inset, a scroll or a jump to the latest. Nothing outside it decides where the view goes. The view says whether the program takes scrolling from the session's input, the program's modes and Shift, and the model picks scroll or pass from the position and the scroll's direction. `pass` returns nothing once the program no longer takes scrolling. Selection stays where it is today, in absolute rows.

### The platforms turn native events into verbs

Each adapter turns native points into pixels with `(points × scale).rounded()` and back, so it passes native values straight through.

- **iPhone, `PhoneHistoryScrollView`.**
  - A pan, a pointer's scroll, the status bar tap and Latest begin a scroll in the direction of their first travel. A touch during a glide or an animation joins the scroll in progress, so the finger takes over where the text is. While no program takes scrolling, or while one does and the person is reading history, the native extent is the content, and the native offset becomes `scroll(to:)`. The native content height is the content's end plus the scroll view's height, with no content inset, so the largest offset is the content's end, a short screen after `clear` can't scroll into blank rows and a keyboard taller than the canvas leaves the extent whole. While a program takes scrolling and the position is on the screen, the native extent is endless, so every gesture's travel reaches the adapter. The extent changes only between scrolls, so mouse reporting turning on mid-swipe waits for the swipe's end, and a scroll down that reaches the screen passes from the next swipe. A scroll moves the position by that travel and stops at the range's edges. `scrollViewWillEndDragging` aims its glide no further than the edge, and a glide that reaches the edge anyway stops there and ends the scroll, so a still view never holds a glide that would swallow the next tap or join the next swipe. A pass sends the travel as `pass`, with the cell under the pan for a program that reports the mouse. Only a scroll in progress moves the position, so UIKit's own offset changes during layout never do.
  - `scrollViewWillEndDragging` sets the glide's target to `resting(at:)`, so a release within half a row of the latest, or of the screen's edge while a scroll stays on the screen, glides there on UIKit's own curve. Output that arrives during the glide is caught by the rule when it ends.
  - The scroll ends at `scrollViewDidEndDragging` without a glide, `scrollViewDidEndDecelerating`, `scrollViewDidEndScrollingAnimation`, `scrollViewDidScrollToTop` or the pan's cancellation. It also ends when the view leaves its window, at `UIApplication.didEnterBackgroundNotification`, when the view switches sessions, when a turn begins and when the program switches screens, and each of those stops the native motion. UIKit skips the end of an animation that's already at its target, so the adapter never starts one there.
  - The status bar tap is UIKit's `scrollsToTop`, declined in `scrollViewShouldScrollToTop` while a program takes scrolling. Latest is `setContentOffset(_:animated: true)` to the latest, and ends with `scrollToLatest()`, so output that arrived during the animation is in view. During an animation the native offset leads, and output never interrupts it. VoiceOver pages are `scroll(by:)`.
  - When the model moves the position outside a scroll, the adapter sets the native offset with `setContentOffset(_:animated: false)`, which also stops a glide or an animation. When the rule moves it during a drag or glide, because output rose under the place, the adapter moves the native offset by the same distance.
  - Latest and the scroll indicator's bottom inset follow the inset on Auto Layout, so they ride the keyboard's curve. Latest sits at the trailing edge, 8 pt above the inset or the home indicator, whichever is higher.
- **Mac, `MacTerminalInput`.**
  - `NSScrollView`'s live scroll, from a trackpad and its momentum or the scroller's knob, begins and ends a scroll. AppKit sends no live scroll for a wheel event without phases or a click in the scroller's track, so a clip view change outside a live scroll is a whole scroll of its own. The adapter ignores the clip view's changes while it resizes or syncs the scroll view, so a window resize never moves the position. While a scroll passes, the wheel's travel becomes `pass`.
  - A trackpad gesture often begins with no travel, so the adapter holds its began event until the first travel picks scroll or pass, then hands it to the scroll view with that travel when the gesture scrolls. The gesture's momentum keeps its pick. Momentum after a pass begins one with `beginPass()`, and momentum after a scroll joins the scroll view's live scroll, so a flick never splits between history and the program.
  - The clip view follows the position, during a scroll too, so output that drops the oldest history under a scroll leaves the clip view on the same line. Only an animation toward where a scroll rests moves it on its own, and that animation stops when its scroll ends, so no animation outlives its scroll.
  - A live scroll that ends within half a row of the latest animates the short distance to `resting(at:)` before it ends. The Latest button animates there the same way and ends with `scrollToLatest()`, and jumps with Reduce Motion on.
  - Shift-Page Up and Shift-Page Down are `scroll(by:)`, which ends any glide in progress first. The scroll view's line scroll is one row, so a wheel click moves a row as it does in other terminals. The inset is always zero, so the screen always fits and a program that takes scrolling gets every scroll.
  - Latest sits at the trailing edge on Auto Layout.

### The inset

The inset is the keyboard's overlap with the canvas's bottom, at any width, so a narrow or floating keyboard counts only where it covers. The key row rides on the keyboard, so the overlap includes it, and with a hardware keyboard the key row alone is the inset.

The keyboard layout guide is the only source. The inset is the canvas's height less the guide's top in the canvas's coordinates, read in the history view's layout and in the canvas's own. Measured on iOS 27.2 on two simulated iPhones, the guide is right at rest, at the view's first layout when the keyboard is already up, with a hardware keyboard where only the key row shows, and for a canvas narrower than the window, where the guide still spans the window. In a turn it's right 30 to 90 ms after the turn begins, about 300 ms before the turn ends. The keyboard's frame notifications aren't a source. During a turn they report stale frames with no duration until the turn has ended, and none arrives when the view appears with the keyboard up.

When the guide moves, UIKit lays out only the views whose subviews follow it. Latest follows it, so the history view, Latest's superview, lays out inside the keyboard's animation whenever the inset changes, and the canvas doesn't. So the history view's layout has the canvas read the guide too. Without that the canvas keeps a stale inset, and the screen never lifts. Reading the guide never causes a layout.

The guide counts the key row a moment late, so on its own it would land the key row's 60 pt outside the keyboard's animation. When the keyboard shows, the layout inside the animation comes without the key row, and a second adds it a few milliseconds later. When it hides, the layout inside the animation stops at the key row, and the rest lands when the animation ends. The key row comes and goes with the terminal's input as first responder. So inside the keyboard's animation, while the input is first responder and its key row isn't on screen yet, the key row counts on top of the guide. UIKit runs the hide's layout inside the input's call to resign. From there until the key row leaves the screen, a guide no taller than the key row counts as no keyboard, so a layout partway through the hide, such as one that output arriving causes, keeps the screen on its way down. The whole move then lands inside the animation, and the screen rides the key row in one motion. A hardware keyboard shows only the key row, and there the guide changes outside any animation, so the screen still steps as the key row comes and goes. The simulator benchmark samples both at 120 Hz, lays the views out again partway through each, and fails when a row leaves the key row's path.

### What the platform doesn't do for us

Each adapter turns off a native behavior only where it would fight the model.

| Behavior | Setting | Why |
| --- | --- | --- |
| Safe area insets on the scroll view | `contentInsetAdjustmentBehavior = .never` | The canvas already starts below the status bar, and its bottom runs into the home indicator's strip so lines aren't cut short there. The model's inset is the only bottom cover. |
| The keyboard resizing the canvas | Only Latest is constrained to `keyboardLayoutGuide`, never the canvas | The keyboard is an inset, so the grid never changes size for it. |
| Status bar tap while a program takes scrolling | `scrollViewShouldScrollToTop` returns false | A full-screen program has no history to go to. Only one scroll view in a window may take the tap, so a host that keeps its own `scrollsToTop` views turns theirs off. |
| Bounce at either end | `bounces = false`, `verticalScrollElasticity = .none` | The content's ends are the oldest line and its last row above the inset. A bounce past the end would drop the screen behind the keyboard. |
| Dismissing the keyboard by dragging | `keyboardDismissMode = .none` | A drag scrolls the terminal. The key row's button hides the keyboard. |
| The scroll view's own hardware keys | `allowsKeyboardScrolling = false` | Arrows and page keys belong to the program. Shift-Page Up and Shift-Page Down scroll history. |
| A pointer's button drag scrolling | The pan takes only direct touches | A button drag selects, as on Mac. Trackpad and wheel scrolling still reach the scroll view's pan, so they scroll and pass the same way a swipe does. |
| The scroll indicator while a program takes scrolling | Hidden | The extent is endless then, so it has no meaning to show. |
| Clip view changes while the Mac view resizes | Ignored | A window resize moves the clip view's bounds, and only a scroll moves the position. |
| The Mac scroll view taking clicks | `hitTest` returns only the scroller | Clicks, drags and the wheel reach the terminal, which forwards a scroll to the scroll view. |

### Drawing the position

Metal draws the rows that cross the canvas less its padding at the position, each at its offset. That can be two more than fit, one partly above and one partly below. The clip is the canvas less its padding, so away from the latest the extra rows fill the strips beside the whole rows, and at the latest the strip under the last row stays background. The renderer already places every row at its own offset and caches its geometry by content, so a part-row scroll rebuilds only the row that enters. The cursor, selection and links draw through the same rows, so they move together.

The offset is in device pixels, and hit testing uses the same value. Glyphs are rasterized on whole pixels, so a fractional offset would make text shimmer during a glide.

### The lift

On iPhone, once the position passes the screen's top, Metal draws the screen at rest and the terminal view rises by the rest, the lift. An app can't draw each frame of the keyboard's curve in step with the keyboard, but Core Animation moves a view inside the keyboard's own animation, so at the latest the screen rides the curve with no code tracking it. The drawing holds the whole screen and the lift never exceeds the inset, so the lift uncovers nothing undrawn above the keyboard. It rests on whole pixels, because Core Animation filters a layer that sits between them. The terminal view rises inside a view that clips at the canvas less its padding, so rows clip at the padding at every position. Selection handles live in the history view, so each one hides while the row it marks is above the padding.

There's one coordinate space, the terminal's cells. What marks text lives in the terminal view or converts from it with UIKit's `convert`, which carries the lift: Metal's rows, selection handles, the link menu's anchor, the caret the keyboard reads and VoiceOver frames. What belongs to the canvas stays outside it: the history scroll view, Latest and the key row. So a drag is never measured in a view that moves under it, and no code adds the lift by hand.

A lift that comes with new rows waits for the frame that draws them, and that frame presents with the Core Animation transaction, so both land together. That's a scroll across the screen's top, or output while the person scrolls over the screen and history grows under it. Every other frame presents on its own, and a lift on its own, like the keyboard's, changes at once. Selection handles and VoiceOver's frames follow it in that same transaction. A frame that presents the other way from the one before waits for the frames still on the GPU, so none of them reaches the screen after it.

### The turn's hold

The view arms the hold's release before it publishes the new grid, so a frame that answers at once ends the hold. The history scroll view sits in the canvas beside the terminal, so it takes the canvas's new bounds in the same layout that gives the viewport its new height. When `frameWait` ends first, the view draws the frame it has at its own grid and asks for the canvas's grid at once.

A taller grid pulls rows of history onto the screen when the cursor sits on the bottom row. While the hold draws the old grid, `alignHeldGrid` draws those rows above it and the viewport lowers the old grid by them, so the prompt doesn't jump when the program answers. The lowering counts against the uncovered height, so with the keyboard up the cursor stays just above the key row while the grid is held and when the program answers. A shorter grid needs nothing, because the rule keeps the cursor in view.

### What goes

- **`PhoneCanvasController`.** The whole keyboard path: `keyboardLayoutBegan`, `keyboardMoveBegan`, `moveWithKeyboard`, `finishKeyboardMove`, `stopFollowingKeyboard`, `checkGeometry`, `keyboardMatchesGuide`, `guideSpansCanvas` and their state. The timers `keyboardWait`, `staleGuideWait`, `keyboardTask` and `settleTask` go with it. What remains is the turn's hold.
- **`CanvasView`.** `keyboardEdge`, `pinnedHeight`, `pinLowerEdge`, `unpinLowerEdge` and `guideShowsKeyboard`, because the canvas always ends at the window's bottom. `easeViewportIntoTurn` and `turnMovesViewport`, because the keyboard no longer moves the canvas during a turn. `alignHeldGrid`'s branch for a shorter grid and the hold's keyboard flag, because the rule places the held rows. Its branch for a taller grid stays. `insetCover`, `bottomCover`, `insetHeight` and `gridBottom`, because rows clip at the padding.
- **`TerminalMetalView` and `PhoneTerminalInput`.** `beforeKeyboardMove` and `beforeViewportResize`, which only started keyboard holds. `historyOffset` in rows becomes the position.
- **`PhoneHistoryScrollView` and `MacTerminalInput`.** Rounding offsets to rows, the half-row re-sync and the two remainders, `programRemainder` and `wheelRemainder`, which become `pass`. The iPhone's separate wheel recognizer goes too, because a pointer's scroll reaches the scroll view's pan and passes the same way a swipe does.

### Timers that stay

- **`frameWait`, 1 s.** The turn's hold ends on the first frame at the new grid. A session that is replaying or reconnecting may never send one, and a loaded device can take a few hundred milliseconds. The wait bounds how long the old grid shows.
- **VoiceOver's page deadline, 2 s.** After a page goes to a full-screen program, VoiceOver reads the program's first line when it redraws. The deadline keeps a later, unrelated redraw from being read as that page.

No timer is left for the keyboard.

### Tests

- A `Viewport` unit test for each row of the mapping, including btop's hidden cursor moving between rows 0 and 16, Vim's cursor moving down the page, a coding agent's footer on the alternate screen, `clear` and short output with the keyboard up, a scroll that stops at the screen's edge and the next one that passes, a release beside the screen's edge, a stop just inside history, a keyboard taller than the canvas, a turn that changes the height and the inset together, a pass after the program stops taking scrolling, a screen switch during a scroll, and `endScroll()` called twice.
- Tests that a scroll across the screen's top changes the lift with the frame that draws its rows and moves selection handles with it, for the turn's hold ordering and `frameWait` ending first, the Mac clip view during a resize and while history drops its oldest rows under a scroll, a place across a resize that edits its line, and the rows around a full-screen program.
- The simulator benchmark's capture of the keyboard showing and hiding at 120 Hz, under a prompt and under a footer.
- An iPhone end-to-end test that raises and hides the keyboard at a prompt on the last row, at a prompt higher up and after tall output, and turns the phone both ways with the keyboard up. It checks that no resize is sent for the keyboard, that the cursor stays above the key row, that a prompt higher up doesn't move and that hiding leaves no empty band and no Latest.
- The rendering test checks the editor's pixels with the keyboard down, where the whole page shows, and captures it once with the keyboard up. The live workflows and under-bars hold the grid a full window tall whether the keyboard is up or down.
