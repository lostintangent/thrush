# Find

Find shows where text appears in the screen and its history. A person or an app gives a query, every match on the canvas is highlighted, and one of them is the current match, which next and previous move through. ThrushCore's viewport finds the matches, keeps them right as output arrives and draws them, so the Mac, iPhone and the browser find the same matches, in the same order, in the same colors. Each platform brings only its controls: a find bar on the Mac, UIKit's find navigator on iPhone, and the app's own bar on the web.

![Find on the Mac in Thrush Dark. The find bar at the top trailing corner holds "unit-042" and reads 2 of 10. The current match, in unit-0428.h, draws on the theme's yellow and the other matches in a yellow tint, and Latest shows at the bottom, since find revealed a match far up in history.](find.png)

## What matches

A match is a run of whole cells on one line whose text equals the query. A line is a row with the rows its soft wraps join, read as a copy reads it, so a match that crosses a soft wrap is one match, highlighted on both rows, and a hard line break ends a line. A blank cell reads as a space, and trailing blanks never match. A wide character, an emoji or a cluster matches all the cells it takes, so "e" doesn't match the first scalar of a decomposed "é". Concealed text matches as it copies. Matches never overlap: in "aaa", the query "aa" matches once, from the first cell. An empty query, or one with a line break or a control character, matches nothing.

Match Case is off by default. Without it, both sides fold case with Unicode's simple case folding, so "STRASSE" finds "strasse" and "ΣΊΣΥΦΟΣ" finds "σίσυφος", but "ß" doesn't find "ss". Find doesn't normalize or fold diacritics, so a decomposed "é" doesn't match a composed one, and "resume" doesn't find "résumé".

**Matches follow the text, and only find moves the view.** The matches are the query's places in the content as it is now. Output's matches are highlighted as it arrives, and the current match moves with its text. Matches in rows that history evicts at its cap, or that a program clears, go with them. A resize finds them again over the reflowed lines and a replay over the replayed content, and through both the current match follows its text, as the selection does. When a program redraws the current match's line, it stays current while its text still matches there. Otherwise nothing is current, and next and previous continue from where it was. A switch of screens, as a full-screen program makes, or a reset finds the matches again in what shows, with nothing current.

Typing a query scans the content once a keystroke, in at most 2 ms on the reference Mac, and with find open a frame of output costs at most 100 µs more than with it closed. [The headless benchmark](../../Benchmarks/headless.md#finding) measures both.

## Order and reveal

Matches are numbered from the newest, so "1 of 12" is the newest match. Output grows down and a person reads back up from the prompt, so next goes to the next older match, up the screen, and previous to the newer one, down. Both wrap around at the ends. Up arrows go to the next match and down arrows to the previous, so they stay spatial.

With a new query or Match Case changed, find starts from the current match when there is one, so typing more of a word keeps its place, and otherwise from the end of the last row the canvas shows above the inset. The current match is the newest match that starts there or before, or the oldest after it when there's none. So at the latest, find starts from the bottom of the screen and goes up. A find before the view first shows the terminal, as when an app restores its query on mount, picks its current match the same way from what the view first shows.

When the current match's rows all show on the canvas, between the find bar and the inset, nothing moves. Otherwise the view jumps, without animation, so the match's first row sits in the middle of what the canvas shows, as close as history allows. That's a person's scroll in [scrolling's](scrolling.md) terms, so output holds the place and Latest brings the person back. Output never moves the view, as [scrolling's rule](scrolling.md#the-rule) says, and scrolling with find open never pulls the view back to the current match.

Ending find clears the highlights and makes the current match the selection, so ⌘C copies it, and leaves the view where it is.

## Drawing

### Precedence

Each cell takes the first of these that covers it: the cursor, the selection, the current match, a match, then the program's own colors. A match replaces the program's ink and paper, as the selection does, and keeps its bold, italic, underline, dimming and blinking. A link's underline still draws over a match. The cursor draws hollow while the search field has the keyboard, as it does whenever the terminal doesn't, so it isn't mistaken for the current match.

### Colors

The colors come from the theme alone, as the selection's do. A theme can set `match` and `currentMatch`, and each one it leaves out starts from the theme's own yellow, `palette.ansi[3]`, never a color the program sets with OSC 4.

- **The current match** draws on the yellow, with black or white text, whichever contrasts more.
- **Other matches** draw on the yellow mixed 35% over the background, in sRGB, with black or white text the same way.

| Theme | Current match | Other matches | Others on the background |
| --- | --- | --- | --- |
| Thrush Dark | `#f0b73f`, black text, 11.6:1 | `#60532f`, white text, 7.6:1 | 2.3:1 |
| Thrush Light | `#7a5d00`, white text, 6.2:1 | `#cec5a5`, black text, 12.2:1 | 1.7:1 |

### The pop

Each time a match becomes current, the current match grows quickly by up to 18% about its middle and eases back to rest over 0.22 s, as Safari's does, so the eye finds it after a jump. Its cells draw over their neighbours while it grows, and nothing else moves. Next, previous and each change to the query pop it, and so does the first content a find before the view showed anything starts on. With Reduce Motion it doesn't grow.

## Platforms

On the Mac and iPhone, VoiceOver announces the count as it changes and reads the current match's line.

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

The app draws its own bar, in its own style, and calls `findNext` as the person types and presses Return, `findPrevious` for ⇧Return, and `endFind` when the bar closes. `onMatches` fires from the frame after a find, and whenever output changes the count or the current match, so "3 of 12" stays right while the program writes. Ending find fires it with no matches. The view doesn't know where the app's bar is, so the bar can cover a match the view considers shown.

### The Mac

A find bar made of AppKit's own controls floats at the canvas's top trailing corner in the Regular glass that [glass](glass.md) describes, clear of the scroller, and resizes nothing. It holds a search field, whose magnifier menu has Match Case and which reads "2 of 6" at its trailing end, up and down arrow buttons, and `xmark` to close it. A reveal keeps the current match below it. The field sits 4 pt inside the bar on every side, with no focus ring, since the bar is only for typing a query. It's 180 pt wide where there's room, and in a narrower split it gives up width down to 120 pt, enough for a short query beside the count. A narrower bar drops the arrows, since Return and ⇧Return still step, and then the close button, since Esc still ends find, and the field keeps what's left. A field without room for the count beside a few typed characters hides the count, and VoiceOver still reads it. The bar keeps 16 pt from each edge, and the terminal never grows to fit it.

- ⌘F shows it with the last query selected and the keyboard in its field. ⌘G and ⌘⇧G find next and previous, opening the bar if it's closed, and so do Return and ⇧Return in the field. ⌘E makes the selection the query when it's on one line.
- The query is the system's find pasteboard, so a query from Safari or Xcode is waiting in the terminal, and one typed here is waiting there.
- The view answers the standard Find menu's actions, `performTextFinderAction:` and `performFindPanelAction:`, so an app's Find menu works with nothing to add. When no menu item claims ⌘F, ⌘G or ⌘E, the view takes the keys itself.
- A click in the terminal gives it the keyboard while the highlights stay, and keys, Esc included, go to the program. Esc in the field and the close button end find, and the terminal takes the keyboard back.

### iPhone

The view's history scroll view has a `UIFindInteraction`, so find shows UIKit's find navigator, which reads "2 of 6" and offers Match Case as its only option. The navigator and the keyboard under it take the theme's appearance, as the key row does, so a light theme under a dark system shows them light.

- ⌘F on a hardware keyboard, and Find Selection in the view's edit menu when the selection is on one line, show the navigator. ⌘E makes the selection the query. The view answers these keys rather than its input, so they still work once a closed client lowers the keyboard.
- The navigator's up arrow finds next and its down arrow previous. In its field, ⌘G and ⌘⇧G are UIKit's own and go down and up, as Safari's do. The Search key lowers the keyboard and leaves the navigator at the bottom.
- The navigator takes the key row's place above the keyboard, 64 points tall against the row's 60, so in portrait it usually covers the same rows and the grid keeps its size. Otherwise the grid changes once, from the keyboard's settled frame, as [the inset](scrolling.md#the-inset) says. With the keyboard down, the inset is the navigator's height above the home indicator.
- The navigator's Done button, or a tap that gives the terminal the keyboard, ends find. The current match becomes the selection without handles or a menu, and a tap on it brings them up. The terminal takes the keyboard back only if the navigator's field had it.
