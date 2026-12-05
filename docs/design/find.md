# Find

Find shows where text appears in the screen and its history. A person or an app gives a query, every match on the canvas is highlighted, and one of them is the current match, which next and previous move through. ThrushCore's viewport finds the matches, keeps them right as output arrives and draws them, so the Mac, iPhone and the browser find the same matches, in the same order, in the same colors. Each platform brings only its controls: a find bar on the Mac, UIKit's find navigator on iPhone, and the app's own bar on the web.

![Find in Thrush Dark and Thrush Light on the Mac, with the query "error". Six matches show, the second newest is current and drawn in the theme's yellow, the others in a yellow tint, and the find bar floats at the top trailing corner reading 2 of 6.](find.svg)

## 1. Scenarios

What the person sees, grouped by who causes the change.

### The person

| Scenario | What the person sees |
| --- | --- |
| Opening find | ⌘F on the Mac shows the find bar at the canvas's top trailing corner, with the last query selected. On iPhone, ⌘F on a hardware keyboard or Find Selection in the view's edit menu shows the find navigator above the keyboard. On the web, the app's own control opens its bar. Nothing on the canvas moves, and the grid keeps its size. |
| Typing a query | Every match on the canvas is highlighted as each letter lands, and the count reads, say, "1 of 12". The current match starts at the newest match the person can see, or the nearest one above it, so at the latest find starts from the bottom of the screen and goes up. While a longer query still matches the current match's text, it stays current. |
| Next and previous | Next goes to the next older match, up the screen, and previous to the newer one, down. Both wrap around at the ends. On the Mac, Return and ⌘G go to the next match, ⇧Return and ⌘⇧G to the previous, and the up and down arrows go up and down. On iPhone, the navigator's arrows go up and down too, and the keyboard's Search key lowers the keyboard, as it does in Safari. |
| A match off the canvas | The view jumps so the match's first row sits in the middle of what the canvas shows, or as close as history allows. A match the person can already see moves nothing. |
| Match Case | Off by default, so "error" finds "Error" and "ERROR". The search field's menu turns it on, on the Mac and on iPhone. |
| Use Selection for Find | ⌘E on the Mac, and Find Selection in the edit menu or ⌘E on iPhone, make the selected text the query. |
| A query with no matches | The count reads "Not found" and nothing is highlighted. A query with a line break never matches. |
| Scrolling with find open | The highlights scroll with their text. Find never pulls the view back to the current match. |
| Selecting or typing with find open | A click in the terminal gives it the keyboard, and keys, Esc included, go to the program. The highlights stay until find ends. The selection draws over the highlights. On iPhone, a tap that gives the terminal the keyboard ends find, as UIKit ends it whenever another view takes the keyboard. |
| Ending find | Esc in the search field, Done, the navigator's close button, or the app's own close ends find. The highlights go, the current match becomes the selection, so ⌘C copies it, and the terminal takes the keyboard back. On iPhone the selection shows without handles or a menu, and the terminal takes the keyboard back only if the search field had it. |
| The cursor while the search field has focus | It draws hollow, as it does whenever the terminal doesn't have the keyboard, so it isn't mistaken for the current match. |
| VoiceOver | The count is announced as it changes, and moving to a match reads its line. |

### The program

| Scenario | What the person sees |
| --- | --- |
| Output at the latest | The view stays at the latest, as [scrolling](scrolling.md#the-rule) says, and new matches in the new output are highlighted as they arrive. The current match rises with its text and may leave the canvas. Next and previous continue from it. |
| Output away from the latest | Nothing on the canvas moves. The count grows as matches arrive below. |
| The program redraws a line that held the current match | When the new text still matches there, it stays current. Otherwise nothing is current, and next and previous continue from where it was. |
| History reaches its 1,000-row cap | Matches in evicted rows go, and the count shrinks. A current match that's evicted leaves nothing current, and find starts again from what the canvas shows. |
| A program clearing history, as `clear` does | The matches in history go with it. |
| A long line that wraps | A match that crosses a soft wrap is one match, highlighted on both rows. A hard line break ends a line. |
| Wide characters and emoji | A match covers whole cells, so "漢字" highlights both wide cells, and an emoji matches the cells it takes. |
| Concealed text | It matches as it copies, and its match draws without its glyphs, as its selection does. |
| Entering or leaving a full-screen program | Find reads the screen that shows. The matches are found again on the new screen, and nothing is current until next or previous. |
| A reset | The same as switching screens. |
| A replay after reconnecting | The matches are found again in the replayed screen and history. |

### Geometry

| Scenario | What the person sees |
| --- | --- |
| A resize that reflows history | Matches are found again over the new lines. The current match follows its text, as the selection does. |
| The iPhone keyboard and navigator | The navigator takes the key row's place above the keyboard. It's 63 points tall against the key row's 60, so in portrait it usually covers the same rows and the grid keeps its size. Otherwise its rows change in one resize, as [the inset](scrolling.md#the-inset) says, from the keyboard's settled frame. The reveal keeps the current match above the navigator. |
| The Search key with the navigator open | The keyboard goes down and the navigator stays at the bottom, so the inset becomes the navigator's height above the home indicator. |
| The find bar on the Mac | It floats over the canvas and resizes nothing. A reveal keeps the current match below it. |
| Rotation and window resizes | The same as any resize. |

## 2. Nouns, verbs and the rule

### Nouns

- **Query.** The text the person or app looks for, with Match Case on or off. Find with no query shows nothing.
- **Match.** A run of whole cells, on one line, whose text equals the query. A line is a row with the rows its soft wraps join, as a copy reads it. Matches never overlap: in "aaa", the query "aa" matches once, from the first cell.
- **Current match.** The one match next and previous move from, which the reveal shows and ending find selects. Matches are numbered from the newest, so "1 of 12" is the newest match. Nothing is current until find starts, and after a switch of screens or a reset.

### Verbs

- **Find.** Next or previous, with a query. With a new query or Match Case changed, find picks the current match from where the person is looking. With the same query, it steps one match older for next or newer for previous, wrapping at the ends. Either way it then reveals the current match.
- **End.** Clears the query, selects the current match and leaves the view where it is.

### The rule

**Matches follow the text, and only find moves the view.** The matches are the query's places in the content as it is now, through output, eviction, reflow and replay. The view moves only when find reveals a current match the canvas doesn't show, never for output, which follows [scrolling's rule](scrolling.md#the-rule).

## 3. Finding

### Reading a line

Find reads each line the way a copy does. A soft-wrapped row runs to the edge of the grid, and the line's last row runs to its last character, so trailing blanks never match. A blank cell reads as a space, a wide cell's second column adds nothing, and a cell with a cluster reads all of its scalars. A match starts and ends on cell boundaries, so "e" doesn't match the first scalar of a decomposed "é".

[LinkFinder](../../Sources/ThrushCore/Viewport/LinkFinder.swift) reads lines much the same way to find URLs, but it reads only each cell's first scalar. Find reads all of a cluster's and keeps each scalar's cell, so it has its own reader. The two share where a row's text ends, `textEnd(in:)` in [Snapshot+Lines.swift](../../Sources/ThrushCore/Viewport/Snapshot+Lines.swift).

### Matching

The query is compared scalar by scalar, leftmost first, and the scan resumes after each match, so matches never overlap. A query with a line break or a control character, or an empty one, matches nothing.

Without Match Case, both sides fold case with Unicode's simple case folding, the one-to-one mappings in `CaseFolding.txt`. ASCII folds with a bit, and other scalars look up a table of 208 runs, each a first scalar, a count, a stride of one or two, and the offset to add. The table ships as 765 bytes, each run's numbers seven bits to a byte with its first scalar as the distance from the last run's, and the first fold unpacks it into words. So "STRASSE" finds "strasse" and "ΣΊΣΥΦΟΣ" finds "σίσυφος", but "ß" doesn't find "ss", which takes the full folding. A script generates the table from `CaseFolding.txt`, pinned to one Unicode version.

Find doesn't normalize, so a decomposed "é", as some macOS file names list, doesn't match a composed one, and it doesn't fold diacritics, so "resume" doesn't find "résumé". Both could come later without changing anything else here.

### Cost

The scan reads each cell once, as a copy does, into the line's scalars, folding each as it reads it, and compares the query along them. A row looks up only the cells that hold its clusters, so a row without one never looks one up.

[ThrushBench](../../Benchmarks/headless.md#finding) times it on the compiler output recording at 200 × 60 with 1,000 rows of history, about 212,000 cells, finding "unit" as a person types it, on an M1 Max under a one-minute load near 300, so the times are rough, and the instructions aren't:

| Workload | Matches | p50 | p95 | Instructions |
| --- | ---: | ---: | ---: | ---: |
| A keystroke, folding case | 2,114 | 0.92 ms | 1.00 ms | 12.8 million |
| A keystroke, Match Case | 2,114 | 0.81 ms | 0.90 ms | 11.6 million |
| A frame of output, find open | 2,114 | 94 µs | 102 µs | 1.19 million |
| The same frame, find closed | | 48 µs | 51 µs | |

A keystroke scans everything and draws the frame. ThrushCore built for WebAssembly runs at 65 to 89% of native speed, as [the comparison](../../Benchmarks/comparison.md) shows, so a browser scans all of history in about 1.5 ms. The whole scan runs only when the query changes, so typing a query costs one scan a keystroke.

## 4. Matches follow the content

The matches are kept sorted, each as the selection ending find would make, from the cell where it starts to the cell where it ends. That's four integers, 16 bytes in the browser and 32 natively. Rows count from the oldest line history keeps, as the selection's do. There's no cap. Finding "e" in that build log keeps 12,277 matches in 196 KB in the browser, and a query that matched each of its 212,000 cells would keep 3.4 MB.

When the viewport takes a new snapshot, it updates the matches from what can have changed. A program can't change a row once it's in history, only push rows into it and evict them. So with the same grid size and screen, and no reset:

1. Every match moves up by the rows evicted since the last snapshot, and those that start in an evicted row go.
2. Matches that end before the old screen's first row stay, because their text hasn't changed.
3. The rest go, and the scan runs again from the old screen's first row to the end. It starts earlier by twice as many columns as the query has scalars, the most a match can span, so it finds a match that crosses into the old screen. It never starts before the end of the last match kept, or before the start of the line that holds the old screen's first row.

That finds exactly what scanning everything again would. A whole scan would find the kept matches again, since their text hasn't changed, and resume after the last of them. Between there and where the scan starts, any match would lie wholly in unchanged text, where the last scan would have found and kept it, so there's none. The one exception is a line whose first rows were evicted, which keeps the matches it had, where a whole scan would read it from its first remaining row. So the update costs a scan of the screen and the rows that scrolled into history since the last frame, about 49 µs a frame with the 200 × 60 screen. A frame whose snapshot hasn't changed costs nothing.

A new query or Match Case, a resize, a switch of screens, a reset or a replay scans the whole content again. Through a resize or a replay, the current match follows its text the way the selection does, through the same mapping of lines. A switch or a reset leaves nothing current.

The current match is kept as its place in the content, so the update moves it like any match. When the text there no longer matches, nothing is current, and the place stays so next and previous continue from it. When its row is evicted, the place goes with it, and find starts again from what the canvas shows, as it does with a new query.

## 5. Order and reveal

### Next goes up

Output grows down and a person reads back up from the prompt, so matches are numbered from the newest, and next goes older, up the screen. ⌘G and Return go to the next match, as they do in iTerm2 and Ghostty, which both go up from the bottom. The arrows are spatial: up goes to the next match, down to the previous.

The alternative is document order, where next goes down, as in a browser, xterm.js's search addon and VS Code's terminal. VS Code binds Enter to previous so it goes up anyway, which shows how a terminal is read. A web app that ports a bar from xterm.js swaps its arrows.

### Where find starts

With a new query or Match Case changed, find looks from an anchor: the current match's start when there is one, so typing more of a word keeps its place, and otherwise the end of the last row the canvas shows above the inset. The current match is the newest match that starts at or before the anchor, or, when there's none, the oldest after it. So at the latest, find starts from the bottom of the screen and goes up. Find previous with a new query starts at the same match.

### Reveal

When the current match's rows all show on the canvas, between the find bar and the inset, nothing moves. Otherwise the view scrolls at once, without animation, so the match's first row sits in the middle of what the canvas shows, clamped to the content. That's a reader's scroll in [scrolling's](scrolling.md) terms, so leaving the latest holds the place as output arrives, and Latest brings the person back. The alternate screen has no history, so it never moves. A reveal ends any glide or animated scroll first.

The Mac passes the find bar's height, so the reveal keeps the match below the bar. The web passes none, so an app's bar over the canvas can cover a match the view considers shown.

## 6. Drawing

### Precedence

Each cell takes the first of these that covers it: the cursor, the selection, the current match, a match, then the program's own colors. A match replaces the program's ink and paper, as the selection does, and keeps its bold, italic, underline, dimming and blinking. A link's underline still draws over a match.

### Colors

The colors come from the theme alone, as the selection's do, and add no theme field. They start from the theme's own yellow, `palette.ansi[3]`, never a color the program sets with OSC 4.

- **The current match** draws on the yellow, with black or white text, whichever contrasts more.
- **Other matches** draw on the yellow mixed 35% over the background, in sRGB, with black or white text the same way.

| Theme | Current match | Other matches | Others on the background |
| --- | --- | --- | --- |
| Thrush Dark | `#f0b73f`, black text, 11.6:1 | `#60532f`, white text, 7.6:1 | 2.3:1 |
| Thrush Light | `#7a5d00`, white text, 6.2:1 | `#cec5a5`, black text, 12.2:1 | 1.7:1 |

Across Solarized, Dracula, One Dark, Gruvbox, Nord, GitHub Light, Terminal Basic and xterm's colors, the other matches' text never contrasts less than 4.9:1, Dracula's. Solarized Light's and Terminal Basic's tints are the faintest on their backgrounds, at 1.4:1. Yellow is what Safari and Xcode highlight matches with, and every theme has one of its own.

Thrush's own themes keep their amber for the cursor, and their yellow sits close to it, `#f0b73f` beside the cursor's `#fd9a01` in Thrush Dark and `#7a5d00` beside `#995500` in Thrush Light. Two things keep them apart. The cursor draws hollow while the search field has the keyboard, and a current match spans as many cells as its query. A one-letter match with the terminal's keyboard back can still look like a block cursor. The alternative is a current match drawn in the other matches' tint with a ring around it, which no theme's cursor resembles, and which costs both renderers an outline they don't draw today.

The color table grows by four entries after the selection's, from 262 to 266: a match's paper and ink, then the current match's. Both renderers draw them from the table, so neither learns anything about find. Metal takes a table of any length, and WebGL's palette texture grows to 266.

### Rows

Each row's cache key gains the columns its matches cover and the current match's, as it holds its links, so a row rebuilds only when its highlights change. The key hashes only the row's generation and width, since rows that differ only in what draws over them are rare, and equality tells them apart. Drawing a frame looks up the first match that ends on or after the canvas's top row by binary search, then walks the matches until one starts below its bottom row, so a frame costs the matches it shows, not all of them.

A row builds its cells in stretches that share one highlight, the stretch before a match and then the match, so the loop over a stretch's cells never asks whether a cell is in a match. A cell under a highlight takes its paper from the table and its ink from the entry after it.

## 7. Platforms

### The web

```ts
view.findNext(query: string, options?: { matchCase?: boolean }): void
view.findPrevious(query: string, options?: { matchCase?: boolean }): void
view.endFind(): void

new TerminalView({
  // …
  onMatches?(count: number, current: number): void,  // current counts from the newest, from 1, or 0 for none
})
```

The app draws its own bar and calls `findNext` as the person types and presses Return, `findPrevious` for ⇧Return, and `endFind` when the bar closes. `onMatches` fires from the frame after a find, and whenever output changes the count or the current match, so "3 of 12" stays right while the program writes. Ending find fires it with no matches.

The module gains two exports, one that takes the query's UTF-8 from the input buffer with Match Case and the direction as flags, and one that ends find. The drawing's header gains the count and the current match's number, so the view fires `onMatches` from the frame where they change, with no other call into the module.

A built-in web bar isn't part of this. Conduit draws its own, and so would an app that wants find in its own style.

### The Mac

A find bar made of AppKit's own controls floats at the canvas's top trailing corner in the Regular glass that [glass](glass.md) describes, clear of the scroller, with its opaque backing under Reduce Transparency. It holds a search field, whose magnifier menu has Match Case and which reads "2 of 6" at its trailing end as Safari's does, up and down arrow buttons, and Done.

- ⌘F shows it and focuses the field. ⌘G and ⌘⇧G find next and previous, opening the bar if it's closed. ⌘E makes the selection the query. Return and ⇧Return in the field find next and previous. Esc in the field and Done end find.
- The query is the system's find pasteboard, so a query from Safari or Xcode is waiting in the terminal, and one typed here is waiting there.
- The view answers the standard Find menu's actions through the responder chain, `performTextFinderAction:` and `performFindPanelAction:`, so an app's Find menu items and toolbar buttons work with nothing to add. When no menu item claims ⌘F, ⌘G or ⌘E, the view takes the keys itself.
- VoiceOver announces the count and reads the current match's line.

AppKit's own find bar, `NSTextFinder`, doesn't fit a terminal drawn with Metal:

- It finds text in a string the view hands it, so the Mac would find different matches, in a different order, from the web and iPhone, and history would be copied into a string on every change.
- It draws its highlights and the current match's indicator itself, in overlay views that ask the view to draw the found characters, where Metal draws everything else.
- Its bar takes room above the content in a scroll view, which would resize the grid and send the program a resize each time find opens or closes, unless the view hosted the bar itself.

The Thrush bar keeps everything a person expects from the system, the shortcuts, the menu, the find pasteboard and the standard controls, and it draws the same matches as every other platform.

### iPhone

The view's history scroll view has a `UIFindInteraction` whose session is Thrush's own `UIFindSession`. The scroll view never takes the keyboard, so UIKit leaves the keyboard to the navigator's field and the terminal. On a view that can, UIKit gives that view the keyboard when Done ends a find whose Search key had lowered it. It reports the count and the current match, shows "2 of 6", offers Match Case as the navigator's only option and doesn't replace. Output calls `updateResultCount()`.

- Each keystroke in the navigator's field calls `performSearch(query:options:)` and then `highlightNextResult(in: .forward)`, even when a result is already highlighted. So `performSearch` only enters the query, and the highlight that follows calls the viewport's find. With a new query, the core picks the current match from where the person is looking in either direction, so typing doesn't step.
- The navigator's up arrow sends `.backward` and its down arrow `.forward`. So the up arrow finds next and the down arrow previous, which keeps them spatial.
- The Search key asks for no result. It lowers the keyboard and leaves the navigator at the bottom, as Safari does.
- UIKit's options include case and diacritic insensitivity by default. Only the case flag counts, and `optionsMenuProvider` trims the menu to Match Case.
- ⌘F on a hardware keyboard, and Find Selection in the view's own edit menu when the selection is on one line, present the navigator, which finds from where the person is looking. ⌘E makes the selection the query.
- In the navigator's field, ⌘G and ⌘⇧G reach UIKit's own Find Next and Find Previous, which send `.forward` and `.backward` as the down and up arrows do. So on iPhone ⌘G goes down, to the previous match, as Safari's does, and the view can't tell it from the down arrow. The terminal never has the keyboard while find is open, so its own ⌘G and ⌘⇧G only open the navigator.
- The navigator sits above the keyboard where the key row was, 63 points against the key row's 60. While it's presented, the keyboard's frame passes through two heights before it settles, so the inset follows the settled frame. The grid keeps its rows when the two cover the same height, and otherwise changes once, as [the inset](scrolling.md#the-inset) says. Once the navigator docks there from where it floated with the keyboard down, the keyboard layout guide ends 34 points short of it, so while find is on, the inset also reaches the keyboard's frame.
- The navigator's close button ends find, and so does a tap that gives the terminal the keyboard. The current match becomes the selection quietly, with no handles or menu, and a tap on it brings them up as on any selection. If the navigator's field had the keyboard, the terminal takes it back, so the keyboard and the key row stay up. If the Search key already lowered it, it stays down. UIKit ends find before the field stops editing, so the view can still tell.
- UIKit calls `performSearch` with the field's query as the navigator shows, before find begins, and once more after it ends, and it can end find twice. The view finds only from when it presents the navigator until find first ends.

An app that wants a Find button of its own, with the keyboard down, has no way to start find in this design. The view can add one when an app asks, likely as a SwiftUI modifier on `TerminalView`.

The alternative is a find capsule of Thrush's own in the key row's place, as the Mac has its own bar. It would keep the key row's height, so the grid never resizes. It costs the system's navigator, which people know from Safari, Notes and Files.

## 8. Regex later

The core keeps everything about find except the matching itself: reading lines, the matches, the order, following output and drawing. The one step a regex changes is matching a line's text, so that step is the seam. When regex comes, each platform supplies a matcher over a line's text, `NSRegularExpression` on the Mac and iPhone, and `RegExp` with the `u` flag on the web, and the core maps each range it returns back to cells. The update in [section 4](#4-matches-follow-the-content) assumes a match is at most twice the query's length in columns, which a regex breaks, so a regex query rescans each changed line from its start instead. Whole Words can come the same way, as a filter on literal matches.

## 9. ThrushBench

Two workloads land with find, on the compiler output recording, `shell-log`, played at 200 × 60 until history holds 1,000 rows. The recording holds no "error", so they find "unit", which each compile line holds twice. [The headless benchmark](../../Benchmarks/headless.md#finding) gives their numbers.

- **Typing** types "u", "un", "uni" and "unit", finding next after each letter and drawing the frame, with and without Match Case. It reports each keystroke's p50 and p95, and the number of matches, which must equal what a copy of the content holds. The budget is 2 ms a keystroke on the reference Mac.
- **Output streams** plays the recording's lines into full history with find open on "unit", one frame a line, and reports each frame's update and drawing beside the same frames with find closed. The matches after every line must equal a whole scan's. The budget is 100 µs a frame above find closed.

## 10. Page bytes

Find adds 4,343 bytes to what a page that shows a terminal loads, gzipped as the check gzips: 4,178 in the view's module, 162 in its script and 3 in the session's module. [R9](../plan.md#requirements-and-acceptance) counts @xterm/addon-search in the page's goal, since an xterm.js app loads it for find, and its ESM build at the pinned beta gzips to 4,549 bytes, so find costs less than the addon it replaces.

The folding table gzips to about 570 bytes on its own, and the rest is code. It stays small through a few helpers that the scan, the update and the drawing share out of line, each marked where it lives.

## 11. Code

- [Viewport+Find.swift](../../Sources/ThrushCore/Viewport/Viewport+Find.swift) holds `findNext`, `findPrevious`, `endFind`, the fold, the scan and the update the viewport runs as it takes each snapshot. The query, the matches and the current match live with the rest of the reader's state in `Viewport.swift`.
- [CaseFolding.swift](../../Sources/ThrushCore/Viewport/CaseFolding.swift) holds the table, which [generate-case-folding.swift](../../scripts/generate-case-folding.swift) writes from Unicode 17.0.0's `CaseFolding.txt`.
- `Snapshot+Lines.swift` holds where a row's text ends, which find and `LinkFinder.swift` share.
- `RowBuilder.swift` and `TerminalTheme.swift` draw matches and add the four colors.
- The views call the viewport. [MacFindBar.swift](../../Sources/Thrush/macOS/MacFindBar.swift) and [PhoneFindNavigator.swift](../../Sources/Thrush/iOS/PhoneFindNavigator.swift) hold each Apple platform's control, over what [TerminalMetalView+Find.swift](../../Sources/Thrush/View/TerminalMetalView+Find.swift) shares. Nothing in the terminal, the screen, the parser or replay changes.

Unit tests in ThrushCore prove the scan over soft wraps, wide cells, clusters and folding, the update through output, eviction, clearing history, a switch of screens, a reset and a resize, the order, the start and wrapping, the reveal, and the drawing's precedence and row keys. Each expectation is written from the text the test writes, not from Thrush. The offscreen pixel tests draw one frame with matches, so Metal and WebGL agree on their colors. The browser check and the Mac's and iPhone's end-to-end smoke tests each add find's happy path: open, type, next, end.
