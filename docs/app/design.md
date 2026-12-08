# Thrush for Mac design

**Thrush for Mac is one sheet of glass with one row of controls on it.** The terminal's canvas is the window, lit faintly by whatever is behind it, and it runs edge to edge under a single strip of Liquid Glass that holds the window buttons, the tabs, New Tab, Settings and the palette's button. There's no title bar, no second row and no status bar. [The spec](README.md) says what the app does, and this document says how it looks and moves.

![A terminal tab in Dark and Light. One strip of glass holds the window buttons, four tabs with their shortcuts, New Tab, and Settings and the palette in a capsule at the corner, over a canvas that takes a soft wash of color from the desktop behind it.](window.png)

Every image here comes from a native prototype on macOS 27.2, with a mock grid in the library's metrics over a stand-in wallpaper. [The glass beside a plain background](#glass) and [the native window tabs](#the-strip) are captures of its window, with the system's own material and glass. The prototype draws every other board offscreen, where the system gives it no material and no glass, so both are imitated there with a blur of what's beneath, a rim and a shadow. The same prototype plays the strip's and the splits' motions, and their numbers were settled by stepping recordings of it frame by frame. The timings of [the strip's menus and a tab's sound](#the-strip), [a page that hasn't loaded](#the-web-tab), [the location field and New Tab's list](#the-location-field), [a moving split](#moving), [a command's bar](#commands), [the close sheet](#closing-a-running-program), [the quick terminal](#the-quick-terminal), [the command palette](#the-command-palette), [the list of themes](#themes) and [the paste sheet](#pasting) haven't been stepped in a recording.

Four rules shape the rest.

- **The canvas is the window.** Content fills every pixel, and the only chrome is glass that floats on it.
- **Every part is the system's.** The material, the glass, the window buttons, SF Symbols, the accent color, focus rings, menus and springs are AppKit's and SwiftUI's own, so the app changes when macOS does.
- **Color is quiet and means something.** A tab's tint names its project, and a mark says something happened. The amber stays the cursor's.
- **Motion follows the hand.** Things start where they were asked for and end where they land, at the pointer's rate, and any motion can be interrupted by the next.

## Glass

The canvas is three layers. At the back is the system's under-window material, `NSVisualEffectView` with `.underWindowBackground`, blending behind the window and always active. Over it the theme's background draws at 70% opacity. The grid draws on top, fully opaque: text, a cell's own background, the selection, find's matches and the cursor. A default background a program sets with OSC 11 is opaque too, since the program chose its inks against that color. A web page is opaque and its colors are its own.

[Glass in Thrush](../design/glass.md) keeps the library's grid opaque because a window showing through at 92% made text hard to read. The material is why this glass reads where that didn't. Both halves below sit over the same window of 13 pt text in the opposite appearance, which is the worst thing a desktop puts behind a terminal.

![The same listing drawn twice over a window of text, in Dark and in Light. On the left, with the background at 92% and no material, the text behind shows through between the terminal's own lines. On the right, at 70% over the system material, the canvas is one even color.](glass.png)

Plain transparency passes every edge behind the window, at the same size as the terminal's own glyphs. The material does two things to what's behind it before the tint is applied. It blurs it until no edge is left: across that page of text the material varies by 4 levels out of 255 in Dark and by none in Light. And it squeezes it into a narrow band, so a white window comes through as `#4E4E4E` in Dark and a black one as `#C6C4C4` in Light.

That band bounds the canvas, so the worst case can be measured. These are captures of the canvas over full-screen fields of white, black, gray and the six saturated primaries, converted to sRGB.

| | Dark | Light |
| --- | --- | --- |
| Opaque background | `#131D27` | `#FBFDFE` |
| Canvas over a white window | `#242C33` | `#F2F3F4` |
| Canvas over a black window | `#181E26` | `#EBECEC` |
| Canvas over saturated colors | `#132D25` to `#271E33` | `#E9F3EB` to `#F3ECF5` |
| Worst case for contrast | white window | black window |
| Default text, opaque and worst case | 14.03:1 and 11.66:1 | 12.54:1 and 10.81:1 |
| Lowest ink, opaque and worst case | bright black, 5.66:1 and 4.70:1 | bright white, 4.52:1, and 4.50:1 once deepened |
| Cursor on the worst canvas | 6.61:1 | 4.86:1 |

**Glass never costs an ink its contrast.** Over the worst a desktop can put behind the window, every ink keeps 4.5:1, or all the contrast it has on its theme's opaque background where that's less. One rule holds every theme to that as it loads. A theme's worst canvas is its background at 70% over the far end of the material's band, `#4E4E4E` under a dark background and `#C6C4C4` under a light one. An ink that falls short against it moves toward white in a dark theme and toward black in a light one, just far enough.

Thrush's Dark comes through unchanged. In Light the two white inks sit at 4.5:1 on the opaque background, with no room to give, so the rule deepens them: white from `#6D767C` to `#646C72` and bright white from `#757575` to `#6B6B6B`. Below 65% Dark's bright black falls under 4.5:1 too, so 70% is the most glass the palette affords with a margin.

A split that doesn't take keys draws its background at 86%, as [focus](#focus) describes.

**Reduce Transparency** and **Increase Contrast** draw the opaque theme, and the strip's glass becomes the theme's opaque backing with its outline, the treatment [Glass in Thrush](../design/glass.md) gives Latest.

![The same window in Dark and Light with Reduce Transparency. The canvas is the theme's opaque background, and the tabs' capsule, New Tab and the corner's capsule are opaque with an outline.](reduce-transparency.png)

The material stays active in a window that isn't key, so a build you're watching beside a browser keeps its look. The strip dims with the system's toolbar glass and the cursor draws hollow, which is how an inactive window reads. The window server draws the material, so the app still draws no frames while nothing changes.

## The strip

The big call is where tabs live, and the design puts them in a glass strip in the toolbar row rather than in native window tabs.

![The same window with macOS's native window tabs. A title bar carries the window buttons and a title, and a second row under it holds four equal tabs with titles only.](native-tabs.png)

Native window tabs are free, and they're wrong for this app in three ways the capture shows.

- **They cost a row.** The title bar and the tab bar are two rows, and the title is shown twice. The strip is one row, and the selected tab is the title.
- **A tab can say only its title.** The spec asks each tab for a kind, a tint, a progress ring and an activity mark. `NSWindowTab` has a title and one accessory view.
- **Each tab is a window.** The spec's motion needs tabs that grow, slide and shrink under the app's control, and a strip that holds still under the pointer. The system animates its tab bar its own way.

What native tabs give for free the app builds: dragging a tab out into a window and into another window's strip, Merge All Windows and Move Tab to New Window in the Window menu, and ⌃Tab, ⌃⇧Tab, ⇧⌘[ and ⇧⌘]. The system's tab overview has no equivalent in version one. The window's title, for Mission Control and the Window menu, is its selected tab's.

![The strip in Dark and Light with every state: two pinned tabs, the selected tab, a tab with a progress ring, a hovered tab with its close button, a tab with an activity dot, a bell, a failed command and a finished one, each with its shortcut, then New Tab with its chevron, a local address button, and Settings and the palette in the corner's capsule.](strip.png)

From the leading edge, the strip holds the window buttons, one glass capsule with every tab, and New Tab. Settings and the palette share a capsule in the trailing corner. Beside it the trailing end belongs to the selected tab, and holds a page's controls, a local address a terminal offers, or the location field. The row between, up to the edge of whatever the trailing end shows, is empty and drags the window, and a double click there zooms it, as on any title bar. The app draws the strip itself, in the window's content under an empty unified toolbar that seats the window buttons in the row, so it owns every frame of the strip's motion. Each capsule is the system's regular glass.

| Part | Size |
| --- | --- |
| The row | 52 pt tall, the unified toolbar's height |
| A terminal's grid | Starts right under the row, in a window and in full screen |
| The tabs' capsule | 36 pt tall, regular glass, 92 pt from the window's leading edge, 8 pt from New Tab |
| The first tab | 96 pt from the window's leading edge, where the system puts a toolbar's first item |
| In full screen | The window buttons leave the row, so the tabs' capsule starts 8 pt from the window's leading edge and the first tab 12 pt. It travels there with Glide as the window enters and leaves full screen, and the row never keeps room for buttons that aren't there. |
| A tab | 28 pt tall, 4 pt inside the capsule, 2 pt apart, a 16 pt icon and a 13 pt title |
| A tab's width | 160 pt, selected or not, and 34 pt when pinned |
| A tab's shortcut | 12 pt in the tertiary label color at the tab's trailing end, 9 pt in |
| New Tab | a glass capsule 36 pt tall and 60 pt wide, with `plus` in its leading 36 pt, a hairline 16 pt tall, and `chevron.down` at 9 pt in its trailing 24 pt |
| The corner's capsule | 36 pt tall and 64 pt wide, regular glass, 8 pt from the window's trailing edge, with `command` in its leading half, a hairline 16 pt tall, and `gearshape` in its trailing half |
| The trailing end | the row's last 200 pt, which the tabs' capsule and New Tab never enter: the corner's capsule, then 128 pt for what the selected tab offers, or the location field's 300 pt and its margins while it's open |

**A tab never changes size because of selection.** Every tab is one width, so selecting moves only the selection, and the tab under the pointer stays under it. While the tabs fit they're 160 pt wide. Past that they all narrow together and share the row equally, down to 72 pt, and then the capsule scrolls under a fade at each end and keeps the selected tab in view. A swipe or the scroll wheel over the strip scrolls it. A title that doesn't fit fades out at its end.

**Shortcuts.** A tab shows the shortcut that selects it at its trailing end, ⌘1 through ⌘8 and ⌘9 on the last, as Mac window tabs do, so a row of short titles never looks empty. A pinned tab, a window's only tab, a tab past the eighth that isn't the last and a tab narrower than 120 pt show none.

**The selected tab** has a brighter fill inside the glass, as the selected segment of a segmented control does, washed with the tab's tint. That fill is the selection. In Light it has a hairline edge and a soft shadow, so it reads over a white page too. Its title is the primary label color at medium weight, and the others are secondary at regular weight. Every frame shows one selected tab. As the selection travels, the tab it leaves keeps the selected title until the wash is halfway, and the tab it reaches takes it in that frame, by when a new tab has grown in.

**A window's only tab has no fill.** The capsule around it already says it's the tab you're in, and a fill inside it would be a pill within a pill on the first window a new install shows. Its icon and title are a selected tab's. As a second tab opens, the fill fades in over 0.15 s on the tab that's selected, and it fades out as the tabs go back to one.

![A window with one tab in Dark and Light. The tab has no fill of its own, so the capsule is the tab.](one-tab.png)

**Icons.** A terminal's icon is a chevron in its tint, and a page's is its favicon, or `globe` until it has one. A favicon draws with 3.5 pt corners, so a square one with its own background sits on the glass as softly as the icons beside it. A tab's title is the spec's: the program's title, or else the running program, or else the folder, unless a person has given the tab one, which no program's title replaces. Resting the pointer shows the full title and folder or address.

**Renaming.** A double-click on the selected tab's title, or Rename Tab in its menu, the Window menu or the palette, turns the title into a field right in the tab, with the title selected so typing replaces it, and an accent ring around the tab as around the location field. Its placeholder is the automatic title. Return or a click away keeps what's typed, and Escape puts the title back. Clearing the field gives the tab its automatic title again. Nothing opens a dialog. A pinned tab shows no title, so it offers no Rename.

**Tint.** A tab's hue is one of the theme's own, so the chrome always belongs to the terminal's palette and follows a theme change. It comes from the tab's project, which is the nearest folder above it with a `.git`, hashed over the theme's blue, magenta, green and cyan, so a project keeps its color across tabs, windows and launches. A project is never red or yellow, because in the strip those mean Failed and Bell, and a red chevron would read as an alarm on a tab where nothing is wrong. Tabs in the home folder have no tint, and a page takes the tint of the tab that opened it. Tab Color in a tab's menu sets any of the six by hand, red and yellow included, or goes back to the project's. The tint colors only the icon, the selection's wash at 16% in Dark and 10% in Light, the handle of a focused split, and the slab that shows where a split will land.

**Marks** take the icon's place, and the icon returns when the tab is selected and seen. A tab shows the first of these that applies.

| Mark | When | Looks like |
| --- | --- | --- |
| Close | The pointer is over a tab that isn't pinned or the window's only one | `xmark` in a 16 pt circle, where the icon was |
| Progress | The program reports progress with OSC 9;4 | A 12 pt ring in the tint, filling clockwise. An error turns it red, and indeterminate progress turns it. |
| Failed | A command [failed](#commands) in a tab you weren't looking at | `exclamationmark.circle.fill` in the theme's red |
| Bell | The program rang the bell or posted a notification in a tab you weren't looking at | `bell.fill` in the theme's yellow, which swings twice as it arrives |
| Finished | A command that ran for 10 s or more ended without failing in a tab you weren't looking at | `checkmark.circle.fill` in the theme's green |
| Activity | Output arrived in a tab you weren't looking at | A plain 7 pt dot in the tint, as an unread message has, with no ring |

**Pinned tabs** sit first, as icons 34 pt wide, with a hairline between them and the rest. They keep their marks and have no close button.

**Sound.** A tab with a page that's playing sound shows four bars at its trailing end, between the title and the shortcut. Both stay, so the title gives up 22 pt and nothing else in the tab moves. The bars are 2.5 pt wide with round ends, 1.5 pt apart, in a 16 pt square on the title's line, and each grows from its middle. They take the tab's tint, or the accent color when it has none, as the Activity dot does, so the strip gains no color of its own for sound. WebKit says only whether a page plays, never how loud, so the bars keep [a rhythm of their own](#tabs-in-motion) and don't pretend to follow the music.

The bars are a button. A click mutes the tab without selecting it, and `speaker.slash.fill` takes their place, at 12 pt and medium weight in the secondary label color, or the label color at 85% on the selected tab and under the pointer. It stays for as long as the tab is muted, whether or not anything plays, through every page the tab visits and from one launch to the next. A click on it unmutes the tab. Under the pointer the button has a 22 pt circle of the label color at 12%, the close button's fill, and takes a click anywhere in it. Its tooltip is “Mute Tab” or “Unmute Tab”. A press that travels 4 pt picks the tab up, as it does anywhere on a tab. The dots that stay for a moment after the sound stops aren't a button, since there's nothing left to mute.

Mute Tab, or Unmute Tab, is also in the tab's menu and the palette while the tab is playing or muted, and always in the Window menu, dimmed on a tab that's neither. A page that mutes itself, as a video that plays on its own does, isn't playing sound, so its tab shows nothing. A tab of several pages shows the bars while any of them plays unmuted and otherwise the muted symbol while any is muted, and Mute Tab and Unmute Tab act on them all. A tab narrower than 120 pt drops its shortcut and keeps the bars. A pinned tab shows the bars or the muted symbol in the icon's place when no mark has it. A click there selects the tab, as it does anywhere on a pinned tab, so a pinned tab mutes from its menu. The button is hidden while the title is a field. VoiceOver reads the tab's value as “Playing sound” or “Muted”, and the button as “Mute Tab” or “Unmute Tab”.

![The strip in Dark and Light, and in both with Reduce Transparency. A pinned tab shows four blue bars in its icon's place and the next a slashed speaker. After the selected tab, a page tab shows the bars between its title and ⌘4, a muted one shows the slashed speaker before ⌘5, and a tab with a magenta tint, under the pointer, shows its close button and magenta bars in a circle.](sound.png)

![One tab at six moments, in Dark over Light. Sound starts: four dots, the first two already rising. Playing: four bars of different heights. Sound stops: four dots. The pointer on it: the bars in a circle, with the tab's close button showing. Muted: a slashed speaker in the bars' place. Reduce Motion: four bars standing still.](sound-steps.png)

**A local address.** When a terminal in the selected tab prints an address on this Mac, such as a dev server's `http://localhost:5173/`, the strip's trailing end offers it as a glass button with `globe` and the host and port. A click opens it in a tab beside the terminal and an Option-click opens it in a split. The button leaves once the page is open or the server stops answering, and it shows the globe alone when the row is short of room.

**New Tab** is two buttons in one capsule, as a Mac toolbar's button is when it has an action of its own and a menu. `plus` opens a terminal at once, and it sits where it would in a circle, so the capsule only adds the chevron beside it. The chevron, or a secondary click on either half, opens [New Tab's list](#the-location-field). The hairline between them is the one after the pinned tabs, and it says the halves do different things, where a chevron alone would make the whole button a menu. Each half takes a hovered tab's fill under the pointer, 4 pt inside the capsule, and the chevron's keeps it while the list is open. Their tooltips are “New Tab” and “More ways to open a tab”.

**The palette and Settings** share the corner's capsule, two buttons in one as New Tab is. `command`, the palette's button, opens [the palette](#the-command-palette) and closes it, and `gearshape` opens [Settings](#settings) and closes it. Each half takes a hovered tab's fill under the pointer and holds the selected tab's fill while what it opens is open, 4 pt inside the capsule. The capsule shows on every tab and never moves, so it's a place the hand learns, where New Tab slides along with the tabs, and `gearshape` keeps the corner itself. So the strip ends as it begins, with a capsule of two buttons and a glass list under it. Their tooltips are “Command Palette” and “Settings”.

**A tab's menu** is the system's menu, so it looks the way macOS draws a contextual menu. On macOS 27 that's titles alone: the system shows a menu item's image only where it chooses to, and it shows no shortcuts in a contextual menu. The app still gives every action one symbol, the same in the menu bar, a tab's menu, New Tab's list and [the palette](#the-command-palette), so the palette's rows and any menu where macOS does show an image can't drift apart.

| Item | Symbol |
| --- | --- |
| New Tab After | `plus` |
| Split Right and Split Down | `rectangle.split.2x1` and `rectangle.split.1x2` |
| Rename Tab | `pencil`, on a tab that isn't pinned |
| Pin Tab, or Unpin Tab | `pin`, or `pin.slash` |
| Mute Tab, or Unmute Tab | `speaker.slash`, or `speaker.wave.2`, on a tab that's playing sound or muted |
| Tab Color | `paintpalette`, with a submenu of Project and the six hues, with a checkmark on the one in use |
| Add to Favorites, or Remove from Favorites | `star`, or `star.slash` |
| Move Tab to New Window | `macwindow.on.rectangle` |
| Close Tab and Close Other Tabs | `xmark` on Close Tab, which stands for both |

A divider follows New Tab After, Split Down, the favorite and Move Tab to New Window.

![A tab's menu in Dark and Light, with its ten items in five groups and a chevron beside Tab Color. It shows no symbol and no shortcut.](menus.png)

## Tabs in motion

Three springs carry every tab motion, given as SwiftUI's duration and bounce.

| Spring | Duration | Bounce | Carries |
| --- | --- | --- | --- |
| Slide | 0.35 s | 0.15 | Tabs making room, closing a gap and settling after a drop |
| Glide | 0.25 s | 0.10 | The selection moving between tabs, and a drop's wash moving between edges |
| Lift | 0.20 s | 0.30 | A tab or split leaving its place under the pointer |

Springs keep their velocity when a new motion interrupts them, so closing three tabs quickly or dropping a tab mid-slide never restarts or snaps anything. With Reduce Motion nothing travels: every change below becomes a 0.15 s cross-fade in place, and a dragged tab still follows the pointer.

| Moment | What moves | Reduce Motion |
| --- | --- | --- |
| **New Tab** with ⌘T or the button | The tab grows from no width at the end of the capsule, so it comes out of New Tab, which slides along ahead of it, and the selection travels to it. Slide. Its icon and title fade in over 0.2 s as it grows. When the row is full, every tab narrows to make room in the same motion. The canvas changes at once, with no fade, because a new terminal must feel instant. The new tab shows no close button until the pointer moves, so a double click on New Tab can't close it. | The tab fades in at full width |
| **A tab from a link** or a local address | The same, growing from the trailing edge of the tab that opened it | The tab fades in beside it |
| **Select** | The selection glides to the tab and its wash turns to that tab's tint on the way. Glide. Nothing else in the strip moves. The canvas changes in the same frame as the click. | The selection cross-fades |
| **Close** | The tab's icon and title fade in 0.1 s as its width closes to nothing and its neighbors close the gap. Slide. If it was selected, the tab that takes its place is. A click on a close button doesn't select its tab first. | The tab fades out and the rest move at once |
| **Close several** | The rest close up at once, however a tab closes. A closing tab gives up its clicks the moment its close begins, so each click lands on whatever is under the pointer then. | The rest move at once |
| **Reopen** with ⇧⌘T | The tab grows back where it was, as a new tab does | The tab fades in |
| **Pick up** | A press selects the tab. After 4 pt of travel it lifts to 104% onto its own capsule of glass with a soft shadow, so the tabs it passes over don't show through its title. Lift. The capsule keeps a gap its size. | No scale, the glass and shadow fade in |
| **Reorder** | The tab follows the pointer exactly, along the strip and inside the capsule. Each neighbor slides aside once the tab covers half of it. Slide. A tab stays among its own, pinned or not, and stops at the hairline, so it never changes width in hand. Pin Tab in its menu is what moves it across. | Neighbors change places at once |
| **Tear off** | Past 24 pt above or below the strip, or past the window's side, the tab leaves the capsule, which closes its gap, and a trackpad gives the generic tick. An emptied capsule fades as it narrows past its height. Its window goes back to the tab it showed before the press. When that was the tab in hand, it shows the one that would take its place had it closed, or an empty canvas when it was the only tab. So what's under the chip is what a drop there would change. The tab stays in hand as it lifted, and from there it moves as [a split does](#moving). A cancel puts it back in its gap, selected again, and a window whose only tab lands somewhere else closes. | The same |
| **Drop** in a strip | The strip opens a gap as the tab comes near and the tab settles into it. Slide. | The tab fades into place |
| **Drop** anywhere else | It lands as a split or a window, or goes back to its gap, as [moving](#moving) describes | |
| **Cancel** with Esc | The tab flies back to its gap. Slide. | The tab reappears in place |
| **A mark arrives** | It scales up from 60% in 0.2 s. A bell swings 12° each way twice in 0.4 s. | It fades in, and the bell holds still |
| **A mark goes** | As its tab comes in front, the mark cross-fades to the tab's icon in 0.15 s while the selection arrives | The same |
| **Sound starts** | The title makes room at once and the bars fade in over 0.2 s as four 2.5 pt dots. Each rises to its low in turn, 0.06 s after the one before, in 0.25 s with ease out. From there each swings between its low and its high for as long as the sound plays, with ease in and out: 5 and 11 pt in 0.36 s each way, 7 and 14 pt in 0.48 s, 5 and 12 pt in 0.42 s, and 4 and 9 pt in 0.54 s. No two bars share a period, so the shape takes a minute to come round again, and no bar ever jumps. | The bars fade in over 0.15 s and stand still at 7, 13, 9 and 5 pt |
| **Sound stops** | Each bar eases down to its dot in 0.4 s. The dots hold for 2 s, so the quiet between two songs never blinks the bars away, then fade out over 0.25 s, and the title takes its room back. Sound that returns while the dots show raises the bars from where they are. | The bars stand for the same 2.4 s, then fade out over 0.15 s |
| **Mute** and **Unmute** | The bars fall to their dots in 0.12 s as they cross-fade to the muted symbol over 0.15 s. Unmuting cross-fades back over 0.15 s as the bars rise the way they start, and when nothing is playing by then the symbol fades out alone. | A 0.15 s cross-fade |

## The web tab

![A web tab in Dark and Light. The tab is like any other, and a glass capsule at the strip's trailing end holds back, forward, the page's icon and address, and reload, beside the corner's capsule. The strip's row is the page's own color.](web.png)

A page has no second row either, and its tab is a tab like any other, with the page's icon and title. What the page needs sits at the strip's trailing end in one glass capsule: back and forward, the favicon and the address's host, with its port when it has one, and reload. The capsule takes the room the row has left, up to 268 pt, and a host too long for it fades out at its end, as a tab's title does. With less than 200 pt the capsule drops the address and keeps its three buttons. While the row has room for all 268 pt and 120 pt of empty row beside it, which is how the window drags, the capsule stays in sight. On a shorter row it shows only while the pointer is over the strip or the page loads, so a crowded row stays quiet. Going between the two is the capsule's own 0.15 s fade. A two-finger swipe goes back and forward, as in Safari.

The capsule stays out of the way, so over a page the strip shows only its tabs. It fades in over 0.15 s when the pointer enters the strip's row, and fades out 0.5 s after the pointer leaves, so passing through on the way to a tab doesn't flicker it. It also shows while the page loads, with reload turned to stop and a 2 pt line in the accent color filling along its bottom edge, so a click on a link always answers. No tab moves for it, and with Reduce Motion it still fades. VoiceOver and Full Keyboard Access reach its buttons whether it shows or not, and it shows while one of them has the keyboard. In a tab of several splits it belongs to the focused split, so it acts on the page that has the keyboard, and the pointer over another split changes nothing.

A page at the window's top runs up under the strip, as a terminal's canvas does. Its content starts below the strip, and scrolls up under it, and a sticky header sticks just below it, as in Safari. The strip's row takes the page's color, so the row and the page read as one surface from the window's top edge: its theme color, else the background at its top edge, so a page whose color is on an inner element or a sticky header shows it, else the page's own canvas, white for a page that sets none. Until a page paints, the row is the color the web view shows then, dark in Dark, never a white row. The row takes the new page's color as it paints, and again when the page moves to another address, sets a theme color or the Mac changes appearance.

A local address that doesn't answer yet is common, since the page often opens before its server is up. The tab then shows the canvas a terminal has, the theme's background over the window's glass, with the system's small spinner in its middle and "Waiting for localhost:5173" 12 pt below it, at 13 pt in the secondary label color. It loads the moment the server answers.

Any other failure shows on the same canvas, centered in the same place, and nothing in it is colored, because a page that didn't load isn't an alarm.

| Part | Looks like |
| --- | --- |
| The symbol | `exclamationmark.triangle` at 28 pt in the secondary label color |
| The title | "Can't open" and the address's host, 10 pt below, at 15 pt semibold in the label color |
| The reason | The system's own words for the failure, such as "A server with the specified hostname could not be found.", 4 pt below, at 13 pt in the secondary label color, centered and wrapped at 360 pt |
| Try Again | The system's glass button at its regular size, 14 pt below. ⌘R does the same. |

The tab keeps `globe` and shows the address's host as its title. In a split too narrow for 360 pt the text wraps 16 pt inside the split's edges.

![A page that hasn't loaded. In Dark the canvas shows a spinner over "Waiting for localhost:5173". In Light it shows a failure: a triangle, "Can't open staging.acme.dev", the reason and Try Again.](waiting.png)

A terminal waits on the same canvas as a page when the server already runs as many terminals as it allows, each with a window or a running program. Under the spinner it says "Waiting for a free terminal" and, 4 pt below, wrapped at 360 pt, "Thrush is running as many terminals as it can. Close one, and this one starts." It starts the moment another terminal closes.

⌘F shows the system's find bar along the page's top, below the strip, since WebKit's public find reports no count and highlights only one match, so it can't drive the terminal's find bar. Safari's Develop menu inspects the page, since an app can't open the Web Inspector itself.

## The location field

![The location field at the strip's trailing end, beside the corner's capsule. In Dark "loc" is typed and completed to localhost:5173, over a glass list of a favorite page behind a quiet fill, another local address and a folder. In Light nothing is typed, and the list shows two favorites with filled stars and five recent pages and folders, with an xmark and an outlined star on the recent under the pointer.](field.png)

⌘T opens a terminal at once, since that's what a new tab is nine times in ten, so nothing stands between the key and the prompt. The field is how a tab becomes anything else. ⌘L, or a click on a page's address, opens the field at the strip's trailing end, where a toolbar's search field opens on the Mac. It's a glass capsule 300 pt wide with the system's focus ring and `magnifyingglass` at its leading edge, and it takes an address, a folder or a command. Empty, it says so with the placeholder "Address, folder or command".

- Open Location, from ⌘L, the File menu or the palette, starts the field empty, over a page as over a terminal, and a terminal's cursor goes hollow. Return opens a tab beside the selected one: a page for an address, a terminal in that folder for a folder, and a terminal running it for a command. ⌥Return opens the same in a split. It never replaces what the tab shows, so the same keys always do the same thing.
- A click on a page's address opens the field holding that address, selected, and Return loads what's typed in that page, as Safari's address field does. New Web Tab opens a blank page at the end of the strip with the field open on it and empty, so what's typed loads there, as Safari's New Tab does. A blank page follows the Mac between Dark and Light.
- A glass list hangs under the field and filters as you type: your favorites, then addresses this window's terminals printed, then recent pages and folders, the latest first. Folders complete as paths do in Go to Folder. With nothing typed it lists your favorites and the five pages and folders opened last. Up and Down move through it and the field completes inline. A row is 30 pt tall with its icon, its address or path at medium weight and, in the secondary label color, a page's title or “New terminal here” beside a folder, and the selected row has [the palette's fill](#the-command-palette) in a 10 pt rounded rectangle.
- A favorite is a page or a folder you keep. Each row has a star at its trailing end, filled for a favorite and shown for the rest on the selected row or under the pointer. A click on the star keeps the row as a favorite or lets it go. A tab's menu does the same for its page or folder, with Add to Favorites or Remove from Favorites.
- Recents are the last 50 pages and folders opened in any window, kept across launches. A recent on the selected row or under the pointer shows `xmark` on its star's leading side, so the stars stay in one column, and a click forgets it. The rows below close up and the next recent comes in at the foot, so the next xmark lands under the pointer. Clear Recents, in New Tab's list, the File menu and the palette, forgets them all and keeps your favorites.
- Esc closes the field and gives the keyboard back. On a new web tab that hasn't loaded anything, Esc closes the tab too, so empty tabs don't pile up.

**New Tab's list.** New Tab's chevron, or a secondary click on New Tab, opens the same list without the field, for a tab that's one click away. It hangs 6 pt under New Tab with their leading edges together, 300 pt wide, and stays 8 pt inside the window. New Terminal Tab, with `plus` and ⌘T at its trailing end, and New Web Tab, with `globe`, come first. Under a hairline are your favorites and the five pages and folders opened last, drawn as the field's rows are, and under a second hairline is Clear Recents, with `clock.badge.xmark`, while there are recents to clear. It's the app's glass list and not a menu, because a menu's row can't hold the xmark that forgets a recent. The row under the pointer is the selected row, as in a menu. Up and Down move the selection, Return or a click opens the row in a tab beside the selected one, ⌥ opens it in a split, and Esc or a click anywhere else closes the list. It fades in over 0.12 s, as the field's does, and a terminal's cursor goes hollow while it's open.

![New Tab's list in Dark and Light, hanging under New Tab's chevron. New Terminal Tab and New Web Tab sit over two favorites with filled stars and five recents, and Clear Recents is the last row. In Dark the pointer is on a recent, which shows an xmark and an outlined star on the palette's fill. In Light the pointer is on a recent's xmark.](new-tab.png)

The field grows from beside the corner's capsule with Glide, or out of the page's controls when they're showing, and the list fades in 0.12 s. While the tabs fit beside it no tab moves. When the row lacks room the tabs narrow together to make it, in the same Glide, as they do for a new tab, and take their widths back as the field closes, which it does the way it came, going back into the trailing end in Glide as it fades out over 0.15 s. The field never covers a tab or New Tab, so the tab you're in stays in view while you type. With Reduce Motion the field fades in at full width, leaves at once, and the tabs change width at once.

## Splits

![A tab split three ways in Dark and Light: Vim on the left, the page it edits at the top right and the dev server under the page. Vim's split is the clearer glass with a solid cursor, and the server's is nearer the opaque theme with a hollow cursor. The page's own color runs up under the strip beside Vim's canvas, and no handle shows.](splits.png)

Splits are panes of the same sheet. A hairline in the separator color divides them, 1 pt wide. Each split's canvas runs up under the strip, and a column's divider runs up with it to the window's top, as a Mac split view's divider runs up through the toolbar, passing under the capsule's glass where the capsule crosses it. The line stops 12 pt short of the window's edges and fades in over its next 24 pt, so it dissolves into the glass rather than ruling the window into a grid, and at the top it dissolves behind the strip. Where it meets another divider it runs on to it at full strength, so a T stays a T. Past its ends, where the line doesn't run, the canvases on either side meet as a single canvas does. Lit, dragged or snapped, the line keeps the same ends. The pointer takes a divider along its whole length below the strip, and the strip keeps it above, so the strip still drags the window. A right-click in a terminal or a page offers Split Right, Split Down and, in a tab of several splits, Maximize Split, or Restore Split, and Close Split, after its own items, and each acts on the split clicked rather than the one with focus. Nothing else is drawn around a split: no border, no header, no gap. The selected tab shows the focused split's icon and title, and the strip's trailing end holds that split's controls when it's a page.

### Focus

The split that takes keys is marked two ways, neither of which dims its neighbors' text.

- **The glass.** The focused split is glass at 70%, and the others step back to 86%, nearer the opaque theme. Text keeps its inks, so in the worst case an unfocused split's default text still reads at 12.9:1 in Dark and 11.6:1 in Light, and a build stays easy to watch there.
- **The cursor.** The library already draws it solid and blinking where keys go and hollow elsewhere.

⌥⌘ and an arrow moves focus to the split in that direction, and a click focuses the split it lands in. The glass cross-fades in 0.15 s, and the split that took focus shows its handle for a moment.

### The handle

Every split has a handle at the top of its canvas, a pill 36 pt wide and 4 pt tall inside the grid's own padding, so it covers no cell. Dragging it [moves the split](#moving). It's hidden at rest and shows when it's wanted, as the Mac's scroll bars do. A tab with one terminal has none, and neither has a maximized split.

| When | The handle |
| --- | --- |
| At rest | Nothing shows |
| The pointer is in the top 32 pt of the split's canvas, below the strip | It shows in the tab's tint on the focused split and at 22% of the label color on another. It fades in over 0.1 s with ease in, so a pointer crossing on its way to a tab shows nothing, and out over 0.15 s. |
| Its split took focus, or the chip flew back into it | It shows in the tab's tint for 1 s, then fades over 0.25 s |

The top 32 pt only watch the pointer. A click, a selection or a scroll there goes to the terminal or the page, and only the handle's own 64 by 10 pt takes a press, where the pointer is the open hand. A pointer within a divider's reach is the divider's alone, and no handle shows while a divider, a selection or the chip is dragged. The handle rides its canvas, so a new split's comes in with its divider from the first frame.

### Creating, resizing and closing

Split motions use one more spring, Settle, at 0.30 s with no bounce. A divider must never overshoot, because the text beside it would reflow twice.

**A moving divider is the edge of the canvas on each side of it.** Two canvases never overlap, which would double the glass and show one split's text through another's, and they never part, which would show the bare material.

| Moment | What moves | Reduce Motion |
| --- | --- | --- |
| **Split** with ⌘D or ⇧⌘D | The divider enters at the focused split's trailing or bottom edge and travels to the middle. Settle. The new split's terminal starts at its final size, so the divider uncovers a grid that never resizes, and its handle is on its canvas from the first frame. The old terminal reflows on every frame as it narrows, anchored at its top leading corner, and never scales. Focus moves to the new split. | The split appears at once, at its size |
| **Reach for a divider** | A divider takes the pointer within 9 pt of width and shows the resize pointer there. A 2 pt line in the label color at 40% fades in over the hairline in 0.1 s with ease in, so a pointer that only crosses it shows nothing, and fades out in 0.15 s. No divider lights while the chip is in hand. | The same |
| **Drag a divider** | The divider stays under the pointer on every frame, with no easing, and keeps its line until the drag ends. Both sides reflow each frame, as the spec's live resize provides. | The same |
| **Snap** | Within 8 pt of giving the splits on its two sides equal room, the divider holds there, a trackpad gives the alignment tick, and its line turns the accent color until the pointer pulls away. Holding ⌘ turns snapping off. | The same |
| **Where dividers meet** | The 15 pt square where a row's divider ends at a column's takes both. Both lines show, the pointer becomes four arrows, and a drag moves every divider that meets there along its own axis, each snapping on its own. A double click evens them all. | The same |
| **Size** | While a divider or the window's edge is dragged, a glass badge in the middle of each terminal that's changing reads its size, such as 54 × 32, in SF Mono. It fades in over 0.1 s, and out over 0.25 s once the size has held for 0.6 s. Opening, closing and maximizing a split show no badge. | The same |
| **Even** | A double click on a divider evens every split along it. Settle. | They change at once |
| **Close** | The split's text fades in 0.1 s while its canvas stays, and its neighbors' dividers travel across it. Settle. Focus moves to the neighbor that took the most. | The split goes and its neighbors change at once |

A split is never narrower than 20 columns or shorter than 4 rows, counted below the strip, and a divider stops there.

![A tab of three splits. In Dark the pointer is on the divider beside Vim, which shows as a gray line 2 pt wide that runs up through the strip's empty row and dissolves short of the window's top and bottom. In Light the pointer is four arrows where the two dividers meet, and both show as gray lines, the row's dissolving short of the window's trailing edge.](dividers.png)

![A tab of three splits in Light with a divider held where the splits beside it are equal. The line is drawn in the accent color and passes under the tabs' capsule, and a glass badge in each of the three terminals reads its size.](arranging.png)

### Moving

A split moves by its handle and a tab by itself, and they move the same way. What's in hand is always the chip: the tab it would be in a strip, lifted onto its own glass as a dragged tab is. What shows beside the chip says what a drop there will do. Until the drop nothing else changes, so a hover moves no canvas and no terminal takes a new size.

![A tab of three splits in Dark and Light with the dev server's split in hand over Vim's trailing edge. A slab of glass in the tab's blue covers the trailing half of Vim's canvas, inset from its edges, with the split's icon and title at its center. The chip sits under the pointer, and the server's split is still in its place without its handle.](moving.png)

| Moment | What moves | Reduce Motion |
| --- | --- | --- |
| **Pick up** | A press on a handle focuses its split. After 4 pt of travel the handle grows into the chip, centered under the pointer. Lift. The split stays where it is, without its handle. A tab pulled out of its strip is the chip already. | The chip fades in |
| **Over an edge** | In the third of a canvas nearest one of its edges, a slab of glass shows the half a drop will take, and a trackpad gives the alignment tick. It fades in over 0.12 s as it grows from 96% of its size. | It fades in at its size |
| **Between edges** | The slab glides to the next half, on the same canvas or another, changing size on the way, and a trackpad gives the alignment tick. Glide. | It cross-fades |
| **Over a strip** | The slab fades out in 0.12 s and the strip opens a gap as the chip comes near. Slide. | The gap opens at once |
| **Off every window** | The slab fades out in 0.12 s and a small window of glass grows under the chip, which sits in it as its tab. Lift. | The window fades in |
| **Anywhere else** | Over the middle of a canvas, or the split's own canvas, the slab fades out in 0.12 s and there's only the chip. | The same |
| **Drop** on an edge | Everything moves at once. The canvas under the slab gives up that half: its divider travels in from the edge and uncovers the split, which is already there at its final size. Where the split left, its neighbors' dividers travel across the empty canvas. Settle. The slab grows the last 6 pt to the split's edges as it fades out in 0.2 s, and the chip fades in 0.1 s. The split keeps the keyboard. | The splits change at once, and the slab and chip fade out |
| **Drop** on a strip | The chip settles into the gap as a tab. Slide. Where a split left, its neighbors' dividers travel across the empty canvas. Settle. | The tab fades into place, and the splits change at once |
| **Drop** off every window | The small window grows into a window where it was dropped, at the size the split had or the size of the window a tab left, 0.4 s with 0.10 bounce. Where a split left, its neighbors' dividers travel across the empty canvas. Settle. | The window fades in |
| **Cancel** with Esc, or a drop where there's only the chip | The chip flies back and becomes the handle again. Settle. A tab flies back to its gap. Slide. | The chip fades out |

![Six moments of one move in Dark. The handle has grown into the chip under the pointer. A slab shows the trailing half of Vim's canvas. The slab has glided to the bottom half. A tenth of a second into the drop, the divider is partway across Vim, uncovering the server's text under a slab that's fading, and the build's divider is partway down the canvas the server left. The server sits between Vim and the build, which fills its column. Off the window, a small sheet of glass holds the chip at its top leading corner.](moving-steps.png)

**The slab** is the system's regular glass in the shape of the half it shows, below the strip and inset 6 pt, with a soft shadow. Its corners are 10 pt, the window's 16 pt less the inset, so a slab in a corner of the window follows it. The glass is washed with the split's tint as a selected tab is, and at its center are the split's icon at 20 pt and its title at 15 pt. A slab too narrow for its title shows the icon alone. The chip is glass above the slab, so the icon and title blur away where it covers them. With Reduce Transparency or Increase Contrast the slab is the theme's opaque backing with its outline, as the strip is, and keeps its tint.

![The same hover in Dark and Light with Reduce Transparency. The slab and the chip are opaque with an outline, the slab keeps its blue, and nothing shows through either.](moving-reduce-transparency.png)

An edge shows no slab when a drop there would leave the splits arranged as they are, or would leave any split narrower than 20 columns or shorter than 4 rows. A drop there cancels.

**The small window** is a sheet of the same glass, 240 by 150 pt with 12 pt corners, with the chip at its top leading corner where its first tab will be. It shows only off every window, the one place a drop makes a window, and says so before the drop does. Inside a window a drop that misses an edge and a strip changes nothing, so a near miss never opens a window.

**What each terminal sees.** A hover resizes nothing. On the drop the moved split's terminal takes its final size once, and its grid holds still while the dividers uncover it. A split whose size changes reflows on every frame of its divider's travel, anchored at its top leading corner. A split that only changes place keeps its grid and travels with its dividers. No terminal is ever scaled, and the split's old place keeps an empty canvas until its neighbors have crossed it.

A tab of several splits moves as one. Its arrangement lands in the half the slab showed, and each of its terminals takes its final size once.

### Maximizing

Maximize Split, ⇧⌘↩, fills the tab with the focused split. Its dividers travel to the tab's edges with Settle and cover the other splits, which keep their size underneath and so never reflow. What a divider has covered isn't drawn, so nothing shows through the maximized split's glass. Nothing cross-fades, because two sheets of glass passing through each other show as a darker band. A maximized split shows no handle, since it has nowhere to move, and the tab shows `arrow.up.left.and.arrow.down.right` beside its title until Restore Split, the same key, brings the dividers back. With Reduce Motion it changes at once.

## Commands

A shell that marks its prompts gives the app each command as one thing: its prompt, what was typed and what it printed. The app uses that to jump between commands, to select one's output and to show which failed. All of it is quiet. A terminal where nothing failed and the pointer is elsewhere looks exactly as it does without the marks.

**The command bar** and a failed command's dot are the only things drawn, both in the middle of the grid's leading padding. The bar is 3 pt wide with round ends, and runs beside a command from 2 pt inside the top of its prompt's first row to 2 pt inside the bottom of its last row of output. The dot is 5 pt across in the theme's red, at the middle of the prompt's first row. A dot reads as a status, as a tab's Failed mark does, where a line beside a prompt would read as a caret. Neither takes a cell or moves text.

| When | What shows |
| --- | --- |
| At rest | Nothing |
| The command failed | Its dot, for as long as the row lasts, in history and after a resume too |
| The pointer is in the padding beside a finished command | The whole bar in the label color at 22%, as an unfocused split's handle is, and the pointer is the arrow. It fades in over 0.1 s and out over 0.15 s. |
| ⌘↑ or ⌘↓ landed on the command | The whole bar in the accent color for 1 s, which then fades over 0.25 s |

A failed command's dot is the head of its bar. The dot stays red, and the bar starts at the dot's middle, so nothing shows above it.

![Four small windows. In Dark, a failed test run with a red dot beside its prompt, and then the pointer in the padding beside it, with the command's bar showing in gray from the dot down. In Light, the next command's three rows of output selected after a click, and then a command scrolled to the top row with its bar in the accent color and Latest at the bottom.](commands.png)

**Failed** means the command ended with a status other than 0. A command you stopped with ⌃C, which ends with 130, isn't marked, and neither is a prompt you abandoned, which has no status. The same rule sets a tab's [Failed mark](#the-strip).

**Jumping.** ⌘↑ scrolls to the nearest prompt above the top row and ⌘↓ to the nearest below it, and the prompt lands on the top row, below the strip. It's the animated scroll Latest makes, and a jump with Reduce Motion. Past the last prompt, ⌘↓ goes to the latest. The bar shows the whole command the press landed on in the accent color, and a press during the scroll goes on from where the scroll was headed.

**Selecting output.** A click on a finished command's bar selects its output: every row after the command line through the last row before the next prompt, rows outside the view included, in the selection's colors. ⌘C copies it. The bar runs the height of the command, so the click works beside any row of it, with the prompt scrolled far out of view. A press that drags selects text as it always does. Select Output in the Edit menu, ⇧⌘A, selects the output of the command at the top of the view, or of the last finished command when the view is at the latest. A right-click in a finished command offers Select Output and Copy Output above Copy.

A command that's still running has no bar to click, and one that printed nothing selects nothing. When ⌘↓ lands on the running command, its bar runs through the cursor's row. A full-screen program has no prompts, so the keys and the padding do nothing there, and the same goes for a shell that sends no marks.

**Moving the cursor.** A plain click, or a tap on the iPhone, in the line you're typing at a zsh prompt moves the cursor there. The shell marks where its prompt ends, and the click sends the left or right arrows that walk the cursor to the character under it, one press for each character, as the program's cursor keys mode says. A click on the right half of a wide character lands on it, and a click past the end of what's typed lands at the end. It works across a line that wraps, and the same in the browser. A press that drags selects as it always does, and a click with a modifier, in a program that reports the mouse or in a terminal another client has taken back does what it does anywhere else. bash and fish don't mark where their prompts end, so a click at their prompts doesn't move the cursor.

## Notifications

A terminal asks for attention three ways: its program rings the bell, its program posts a notification with OSC 9 or OSC 777, or a command that ran for 10 s or more ends. A command that fails sooner asks more quietly, with its tab's mark alone. What the app does depends only on whether the split is in front of you, which means its tab is selected, no maximized split covers it, its window is key and Thrush is the active app.

| What happened | In front of you | Anywhere else |
| --- | --- | --- |
| **The bell** | The system's alert sound, at most once a second | The tab's Bell mark. With Thrush active, the alert sound as well. With another app active, a notification. |
| **A program's notification** | Nothing | The tab's Bell mark and a notification |
| **A long command ended** | Nothing | The tab's Finished or Failed mark and a notification |
| **A shorter command failed** | Nothing | The tab's Failed mark, with no notification |

A command fails as [Commands](#commands) says: it ends with a status other than 0, and the 130 of a command stopped with ⌃C isn't a failure.

The alert sound is `NSSound.beep()`, so it's the sound and volume the Mac is set to, and it flashes the screen for people who've asked for that. A notification is the system's too, so its banner, its sound and Focus are set where every app's are.

| Notification | Title | Body |
| --- | --- | --- |
| The bell | The split's title, as its tab would show it | "Bell" |
| A program's | The program's title, with the split's title as the subtitle. When the program gives none, the split's title. | The program's text |
| A long command | The title the split had while the command ran, such as "swift" | "Finished in 2 min 14 s", or "Failed with exit status 1 after 2 min 14 s" |

A tab a person has given a title lends it to every notification from its splits, in place of the split's title.

**A click** on a notification brings its window forward, selects its tab and gives its split the keyboard, restoring a maximized split that covers it.

**Nothing lingers.** A split's notifications stack together in Notification Center, and a newer one of the same kind replaces the last. When the split comes in front of you, its notifications leave Notification Center as its tab's mark goes. The Dock icon's badge counts the tabs showing a Bell, Finished or Failed mark.

The app asks to send notifications the first time it has one to send, never at launch. Without permission the marks, the badge and the alert sound still work.

## Closing a running program

A tab, split or window whose terminals are all at their prompts closes at once. One that's running something else asks first, in the system's alert as a sheet on its window.

| Part | Says |
| --- | --- |
| Title | What would close, as `Close "vim"?` for a tab or split, "Close this window?" or "Close 4 tabs?" |
| Text | What would end, by name up to three: "vim is still running.", or "vim, npm and 2 other programs are still running." Then: "They keep running for 30 seconds, and ⇧⌘T brings them back until then.", or "It keeps running" and "brings it back" for one. |
| Buttons | Close, which Return presses, and Cancel, which Esc presses |
| Checkbox | The alert's own, "Don't ask again". Settings turns it back on with "Ask before closing a running program". |

![A tab of three splits in Dark and Light under the system's alert. The window is dimmed, and the alert shows the title Close "vite"?, the two programs still running and how long they keep running, a "Don't ask again" checkbox, Cancel, and Close in the accent color at the trailing end.](closing.png)

Close is the default and isn't drawn as destructive, because for 30 s it can be undone. Quit never asks, since every terminal outlives the app. Quit and Close All Terminals does, in an alert that counts the programs it would end, with Close All drawn as destructive and Cancel as the default, because nothing brings those back.

A terminal closes on its own when its program ends, however it ends, as ⌘W would close it: its split with the Close motion, its tab with its last split and its window with its last tab. Nothing is left for ⇧⌘T to bring back. A terminal that has only lost its connection stays open.

## The quick terminal

The quick terminal is one terminal that's a keystroke away from any app. It's a sheet of the same glass as a window, with no strip and no window buttons, that hangs under the menu bar of the screen you're typing on.

| Part | Is |
| --- | --- |
| The sheet | 8 pt inside the screen's sides and 6 pt under the menu bar, with the window's 16 pt corners, its shadow and its canvas. It floats over every app and every full-screen space. |
| Its height | 45% of the screen's at first. Its bottom edge drags to resize it, and it keeps the height per screen. |
| The hotkey | None until Settings records one, since any default would take a key from another app. Its row's tooltip in Settings says ⌃\` is the usual choice. It works from any app. The app in front stays in front, and has the keyboard back when the sheet leaves. |
| The menu bar item | Thrush's mark as a template image. A click summons the sheet, as Quick Terminal in the palette does, and a Control-click or right-click offers Settings and Quit. Settings can hide it. |
| The terminal | Starts in the home folder the first time and keeps running while the sheet is away, as any Thrush terminal does. When its program ends, the sheet leaves and a new one starts behind it, so a summon never finds it empty. |

| Moment | What moves | Reduce Motion |
| --- | --- | --- |
| **Summon** with the hotkey, the item or the palette | The sheet slides down from under the menu bar by its own height as it fades in. Settle. Its text is already there, and it takes the keyboard in the first frame, so typing never waits for the motion. | It fades in over 0.15 s |
| **Dismiss** with the hotkey, the item, ⌘W or a click in another window | It slides back up and fades in 0.2 s, and the app that had the keyboard has it again | It fades out |

![The top of a screen in Dark and Light with a browser in front. The quick terminal hangs under the menu bar across the screen's width, a sheet of the window's glass with one terminal and no strip, and Thrush's item sits among the menu bar's own.](quick-terminal.png)

## The command palette

⇧⌘P, or the button at the strip's trailing corner, opens a panel of regular glass over the window that runs every action, goes to any open tab and opens a favorite or recent folder. Its actions are the menu bar's commands, each with its symbol and the shortcut its menu shows, so a command added to a menu is in the palette too.

| Part | Size |
| --- | --- |
| The panel | 600 pt wide, or the window's width less 48 pt, centered, its top 96 pt below the window's. 14 pt corners and a soft shadow. |
| The field | 48 pt tall, with `magnifyingglass` and 17 pt text. The placeholder reads "Actions, tabs and folders". |
| A row | 32 pt tall, with a 16 pt icon, a 13 pt title and a trailing detail in the secondary label color. A symbol draws at 13 pt and medium weight in the secondary label color, so it holds its own beside the title. The detail is an action's shortcut, a tab's window when there are several, or a folder's path. An action that's a toggle, such as Secure Keyboard Entry, shows `checkmark` at 13 pt and medium weight in its shortcut's place while it's on, as its menu does. A tab's icon is the one its tab shows, in its tint with its mark. |
| The list | Up to 9 rows under a hairline, then it scrolls. Tabs, Actions, Settings and Folders each sit under a header 28 pt tall, in 11 pt semibold in the secondary label color. |
| The selected row | A fill of the label color at 14% in Dark and 10% in Light, in a 7 pt rounded rectangle inset 6 pt from the panel's edges. The row's text and icon keep their colors, so a tab's tint and mark still read on it. It starts on the first row. |

![The palette over a tab of three splits. In Dark nothing is typed, so it lists the other tabs, each with its tab's icon, and then actions with their shortcuts, with a quiet fill behind the first row. In Light "sp" is typed, and it lists three actions and two folders with their paths, with the matched letters in bold. The first tab shows the Finished mark in the strip and in its row, and the palette's button holds its fill.](palette.png)

With nothing typed it lists the other open tabs, most recently used first, then the actions used last, so ⇧⌘P and Return go back to the tab you were last in, the way ⌘Tab goes back to an app. Typing matches letters in order, and a match at the start of a word ranks above one inside it. The letters a row matched draw bold. When nothing matches, the list is one centered row that reads "No matches" in the secondary label color, and Return does nothing. ↑ and ↓ move the selection, Return acts and Esc, ⇧⌘P or a click outside closes. A click on a row acts on it, and the pointer alone never moves the selection. Return on a tab selects it, in any window. On a folder it opens a tab there, and with ⌥ a split. On an action it runs it on the focused split.

The panel grows from 96% as it fades in over 0.12 s and fades out in 0.1 s, and only fades with Reduce Motion. The list changes at once as you type, with no motion. With Reduce Transparency or Increase Contrast the panel is the theme's opaque backing with its outline, as the strip is. With Increase Contrast the selected row's fill is deeper and has a 1 pt outline, so the selection never rests on a faint fill alone.

**Settings are in the palette too.** Typing finds each of [Settings](#settings)' rows under its own header, drawn as an action's row with the setting's value where a shortcut would be. With nothing typed none of them list. Return on a choice turns the palette into that choice's list, as Theme always has: the selection starts on the one in use, ↑ and ↓ preview it on the terminals, Return keeps it, and Esc puts back the one you had. Return or a click flips a switch and leaves the palette open, since the next one may want flipping too. Font Size steps with its two buttons, and with − and + while its row is selected, which then don't type into the field. The hotkey records in its row. Theme in the View menu is the Theme setting, so the palette lists it once, with its value. Settings itself, with ⌘, beside it, is an action that opens the list under the gear.

![The palette finding a setting. In Dark “font” is typed, and Font and Font Size list under a Settings header with their values, with Font selected. In Light the palette is the list of fonts, each in its own face with a sample, SF Mono has the checkmark, Menlo is selected, and the terminals are drawn in Menlo. The palette's half of the corner's capsule holds its fill.](palette-settings.png)

**Every list selects the same way.** The list of themes, Settings and the location field's list use this fill too. The system's accent would be the loudest thing in the window and would say only "selected", and it would turn a tab's tint, a mark and a theme's hues white on the one row you're about to choose.

## Themes

Thrush's own light and dark themes follow the system, and they're what a new install shows. The gallery holds the others, and it's the palette: Theme in the View menu, or Theme found in the palette, turns the palette into the list of themes. [Settings](#settings) lists the same rows on Theme's page.

| Part | Is |
| --- | --- |
| The field | The palette's, with the placeholder "Theme" |
| A row | The palette's 32 pt row, with a 16 pt swatch of the theme's background, its name, and six 8 pt dots in its red, yellow, green, cyan, blue and magenta. It ends in a 16 pt slot with `checkmark` on the theme in use. |
| A theme with a light and a dark | Follows the system as Thrush's does. Its swatch is cut corner to corner, light above and dark below. |
| A theme with one appearance | Gives its windows that appearance while it's in use, whatever the system's is, so the strip's glass, a sheet and a page all match the canvas |
| The list | Thrush first, then the themes with both appearances, then the rest, each group by name. The selection starts on the theme in use, so opening the list changes nothing. |

![The palette as the list of themes over a tab of three splits, in Dark and Light. Each row has a swatch cut corner to corner, the theme's name and six dots of its hues, and Dracula's swatch is one dark square. Gruvbox is selected behind a quiet fill that leaves its hues their colors, and the terminals behind are already drawn in it. Thrush, the theme in use, has the checkmark.](themes.png)

**The preview is your own terminals.** As ↑ and ↓ move the selection, or typing narrows the list to its first match, every terminal in every window redraws in the selected theme in the same frame, and each tab takes its tint from that theme's hues. No thumbnail shows a theme as well as the build you were just reading. Return keeps the theme. Esc, ⇧⌘P or a click outside puts back the one you had.

Every theme draws over the glass as Thrush's do, with its background at the same 70%, and its colors are its own. [The glass's rule](#glass) holds each one as it loads, so glass costs no theme its contrast: an ink the worst desktop would leave short is deepened just enough to keep what its theme gave it. With Reduce Transparency or Increase Contrast the theme is opaque and every ink is the original.

## Pasting

A paste goes straight to a program that has turned bracketed paste on, since it then knows the text was pasted and holds it for you, as zsh and fish do at their prompts. Without that, every line of a paste arrives as if you'd typed it and pressed Return. So a paste of several lines, or of text that ends with a new line, asks first, in the system's alert as a sheet on its window. Dropped text asks the same way.

| Part | Says |
| --- | --- |
| Title | "Paste 12 lines into bash?", naming the program that would take them, as the close sheet names what's running. For one line that ends with a new line, "Paste into bash and press Return?" |
| Text | "bash takes each line as if you'd typed it and pressed Return." |
| The paste | Under the text, in the terminal's font at 12 pt, in a box that scrolls and is exactly 8 lines tall with its insets, so no part of a ninth line shows. Lines don't wrap. A character that wouldn't show, such as an escape, is drawn as its control picture, such as ␛, so nothing in a paste is hidden. |
| Buttons | Paste and Cancel. Cancel is the default, which Return and Esc press, because a Return typed out of habit after ⌘V mustn't run anything. ⌘V again presses Paste. |
| Checkbox | The alert's own, "Don't ask again". Settings turns it back on with "Ask before pasting several lines". |

![A terminal at a bash prompt in Dark and Light under the system's alert. The window is dimmed, and the alert shows the title Paste 12 lines into bash?, what bash would do with them, the paste's first eight lines in a box in the terminal's font with each escape drawn as a small ESC, a "Don't ask again" checkbox, Paste, and Cancel in the accent color at the trailing end.](pasting.png)

## Updates

An update never interrupts. The app looks at Thrush's releases when it opens and once a day, downloads a newer one in the background and installs it when the app quits, so the next launch is the new version. Nothing asks, and no window opens.

| When | What shows |
| --- | --- |
| An update is ready | Check for Updates in the Thrush menu becomes Restart to Update, and the palette lists it. One notification, the system's, says "Thrush 0.14 is ready" and "It installs when you quit. Restart now and every terminal keeps running.", with a Restart button. It's sent once for a version. |
| Restart to Update | The app quits and opens again as the new version, with every window, tab and split where it was and every terminal still running. It never asks about running programs, as Quit doesn't. |
| Check for Updates | The system's alert says what it found: "Thrush is up to date", with the version, or that a newer one is downloading and installs when you quit |
| What's New, in the Help menu | Opens the release's notes in a web tab |

## Finder and the Dock

| From | What happens |
| --- | --- |
| New Thrush Tab Here, in Finder's Services menu for a folder or a file | A tab opens in the folder, or in the file's folder, in the window used last, and Thrush comes forward. With no window open, one opens. |
| Folders dropped on the Dock icon | The same, with a tab for each and the last one selected. Nothing dropped is ever run. |
| The Dock icon's menu | New Window and New Tab, then the favorites and recents New Tab's list shows |

The tab arrives as any new tab does, at the end of the capsule. The Dock icon's badge is [the count of marked tabs](#notifications).

## Settings

Settings is a list in the window, with no window of its own. `gearshape` in [the corner's capsule](#the-strip) opens it, and so do ⌘,, Settings in the Thrush menu, Settings in the menu bar item's menu and Settings in the palette. It's the app's glass list, the one New Tab's chevron opens, at the strip's other end. It hangs 6 pt under the capsule with their trailing edges together, 340 pt wide, and stays 8 pt inside the window, scrolling when the window is shorter than it. It sits in the window's corner so the terminals it changes stay in view beside it.

![Settings as a glass list under the gear at the strip's trailing corner, in Dark and Light. Nine rows in three groups each show a value: a choice with a chevron, a size between two buttons, a hotkey on a chip, and three switches. In Dark the pointer is on Font. In Light the hotkey's row is selected and its chip reads “Type a hotkey” inside an accent ring.](settings.png)

Each of its nine rows shows its value, and a hairline divides them into three groups.

| Row | Symbol | Shows | A click or Return |
| --- | --- | --- | --- |
| Theme | `swatchpalette` | The theme in use | Opens the themes |
| Font | `textformat` | The family in use | Opens the monospaced families this Mac has, SF Mono first |
| Font Size | `textformat.size` | The size between `minus` and `plus` | Each button steps it a point, and so do − and + on the keyboard while its row is selected |
| Option as Meta | `option` | Off, Left Option Key, Right Option Key or Both Option Keys | Opens those four |
| Quick Terminal Hotkey | `keyboard` | The keys on a chip, or “Record Hotkey” | Records. The chip reads “Type a hotkey” inside an accent ring, and the next keys typed with a modifier are the hotkey. Esc stops, and Delete clears it. The row's tooltip reads “Works from any app. ⌃\` is the usual choice.” |
| Shell | `terminal` | The shell new terminals start | Opens your login shell, which is the default, the other shells in `/etc/shells`, and Other, which closes the list and picks one in the system's open panel |
| Show Quick Terminal in Menu Bar | `menubar.rectangle` | A switch | Flips it |
| Ask before closing a running program | `xmark.circle` | A switch | Flips it |
| Ask before pasting several lines | `doc.on.clipboard` | A switch | Flips it |

A row is 30 pt tall, as in New Tab's list, with a 16 pt symbol in the secondary label color, a 13 pt title at medium weight, and its value at its trailing end in the secondary label color. A choice ends in `chevron.right`, and a switch is the system's smallest. The row under the pointer is the selected row, as in a menu, on the palette's fill.

**A choice's page** takes the rows' place, under a header with `chevron.left` and the setting's name in semibold. A click on the header, ← or Esc goes back. A page opens with the choice in use selected, so opening it changes nothing. Each choice ends in a 16 pt slot with `checkmark` on the one in use, because here the selection follows the pointer and can't say which is yours. A theme's row has its swatch and its six hues, as in [the palette's list](#themes). A font's row is drawn in its own face with `0O 1lI {} ->` at its trailing end, so two families can be told apart before either is tried. Two pages end in a note, in 11 pt in the secondary label color under a hairline. Option as Meta's reads “A Meta key sends Escape and the key, for shortcuts such as ⌥B and ⌥F at the prompt and in Emacs. An Option key that isn't Meta types characters such as é and ∂.” Shell's reads “The next terminal that opens starts it, and open ones keep theirs.” A page shows up to ten choices and then scrolls under its header.

![A choice's page in Dark and Light. In Dark the list shows nine themes under a header with a back chevron, Thrush has the checkmark, the pointer is on Gruvbox, and the terminals and the tabs' tints are already Gruvbox's. In Light it shows eight fonts, each in its own face with a sample, SF Mono has the checkmark, the pointer is on Menlo, and the terminals are drawn in Menlo.](settings-choices.png)

**The preview is your own terminals.** On Theme's page and Font's, every terminal in every window redraws in the selected choice in the same frame, as [the list of themes](#themes) does. ↑ and ↓ preview at once. The pointer previews a row once it has rested there for 0.1 s, so crossing the list on the way to a row flashes nothing, and the terminals go back to the one in use when it leaves the page. A click or Return keeps the choice and goes back to the rows, and going back any other way keeps the one you had. Font Size redraws every terminal on each step. Every change is made as it's shown, with nothing to save and nothing waiting for the list to close.

**Opening and closing.** The list fades in over 0.12 s, as New Tab's does. ⌘, opens it with its first row selected, and the gear opens it with none selected until the pointer or an arrow reaches one, so a stray key changes nothing. With no window open, ⌘, opens one first, and from the menu bar item Thrush comes forward with it. Esc on the rows, ⌘,, the gear or a click anywhere else closes it. Going to a page and back, the rows cross-fade in 0.12 s while the list's height travels with Glide and its top and trailing edges stay put. With Reduce Motion the height changes at once. A terminal's cursor goes hollow while the list is open.

**Keys and VoiceOver.** ↑ and ↓ move the selection, Return acts on a row, → opens a choice as Return does, and typing selects the row that starts with what's typed, as in a menu. VoiceOver hears a list named Settings. A row reads its name and its value, “Font, SF Mono”, a switch is a switch, and on a page the choice in use reads as selected. With Reduce Transparency or Increase Contrast the list is the theme's opaque backing with its outline, as the strip is.

![The list with Reduce Transparency, in Dark and Light. In Dark it's opaque with an outline, with Theme selected. In Light it shows Option as Meta's four choices, with Left Option Key selected and checked, over the note about what a Meta key sends.](settings-reduce-transparency.png)

[The palette finds every setting too](#the-command-palette), for whoever would sooner type its name.

**Secure Keyboard Entry** is a checked item in the Thrush menu under Settings, as it is in Terminal, with `lock.shield`, and it's saved like a setting. While it's on and Thrush has the keys, in a window or the quick terminal's sheet, macOS keeps every other app from reading what's typed. It turns off whenever Thrush loses the keys, so no other app inherits it.

## What this needs from Thrush

The app uses only Thrush's public API, so each of these is a library feature that every app gets. The first four are among [the spec's gaps](README.md#how-its-built).

| Need | Used for |
| --- | --- |
| `TerminalTheme.backgroundOpacity`, which draws the theme's background below full opacity over whatever is behind the view and keeps every other color opaque | Glass, and the denser glass of an unfocused split |
| A grid that reflows on every frame of a divider's travel | Creating, resizing and closing splits |
| Output arriving, for a tab that isn't showing | The Activity mark |
| The running program | Titles, a long command's notification among them |
| A terminal's program ending | Closing its split |
| The local addresses a terminal shows | The address button and the field's list |
| The grid's size as it changes | The size badge |
| Command marks drawn and acted on by the view: the bar in the padding, the jump between prompts and the selection of a command's output | [Commands](#commands) |
| A command's start, and its end with its status, as each happens | The Failed and Finished marks, and a long command's notification |
| The bell and a program's notifications, as each happens | The Bell mark and [notifications](#notifications) |
| A paste of several lines, or one that ends with a new line, held for the app's answer while the program hasn't turned bracketed paste on | [Pasting](#pasting) |
