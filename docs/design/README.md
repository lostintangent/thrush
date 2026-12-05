# Thrush on Mac and iPhone

**Thrush draws a cool blue-gray grid on Mac and iPhone.** Its dark and light themes follow the system appearance by default. They share the same font, grid geometry, native controls and interactions. An app can supply a custom theme.

## Dark

![The dark theme on Mac and iPhone, with shell output, a Vim buffer, keyboard-open portrait and landscape views with the floating key row, and cursor and selection details](dark.png)

The canvas continues to the iPhone safe areas. With the keyboard down, the grid's last rows run on under the home indicator, while Latest and the scroll indicator stay above it. On Mac, the native title bar carries the window controls. The terminal owns the space below it. The amber from the Thrush mark is reserved for the cursor. Build stages and Vim syntax keep their own ANSI colors. On iPhone, one glass capsule of keys floats above the keyboard with Esc, Ctrl, Tab, the arrows and Hide Keyboard.

| Setting | Value |
| --- | --- |
| Mac type | SF Mono Regular, 13 pt on rows 9/7 of the type size, 33 px at 2× |
| iPhone type | SF Mono Regular, 13 pt on 18 pt rows, both scaling together |
| iPhone Dynamic Type | With no app size, the type scales like body text, from 11⅓ pt at the smallest size to 17 pt at the largest standard size, and stays at 17 pt through the accessibility sizes |
| First baseline below row top | 13 pt at the default size |
| Mac grid padding | 12 pt horizontally, 10 pt vertically |
| iPhone grid padding | 10 pt horizontally, 8 pt vertically |
| Default foreground / background | `#E3EAF0` / `#131D27` |
| Cursor / glyph under block | `#FD9A01` / `#000000`, derived |
| Selected background / text | `#466B85` / `#FFFFFF`, derived |
| Contrast, default / block glyph / selected text | 14.03 / 9.80 / 5.67 to 1 |
| Opaque backing | `#1D2934` |
| Key row dividers | `#E3EAF0` at 30% opacity, 2.23:1 on the glass and 2.41:1 on the opaque backing |
| iPhone Duo grid | 45 × 36 portrait and 71 × 25 landscape with the keyboard down, and 45 × 18 and 71 × 11 with it up. The grid fits above the keyboard and key row. Derive the live grid from the safe areas and the keyboard layout guide. |

## Light

![The light theme on Mac and iPhone, with the same shell output, Vim frame, selection, cursor and keyboard-open views as the dark theme](light.png)

Blue-gray text sits on a cool white canvas. The amber cursor deepens to ochre so a two-point bar is visible on white. The same 670 × 470 pt Mac window fits 80 × 24 cells in either appearance. Portrait and landscape keep the same grids as the dark theme.

| Token | sRGB value | Contrast |
| --- | --- | --- |
| Default foreground / background | `#233442` / `#FBFDFE` | 12.54:1 |
| Cursor / glyph under block | `#995500` / `#FFFFFF`, derived | Cursor on canvas 5.63:1, block glyph 5.75:1 |
| Selected background / text | `#7391A6` / `#000000`, derived | Selected text 6.33:1, highlight against canvas 3.25:1 |
| Opaque backing | `#E8EEF1` | |
| Key row dividers | `#233442` at 30% opacity | 1.78:1 on the glass and 1.76:1 on the opaque backing |

The ratios below use WCAG relative luminance for opaque sRGB against `#FBFDFE`. Yellows are ochres. The white slots use a cool gray and a neutral gray so ordinary and bright white text both remain readable. Those two inks also reach 4.53:1 and 4.56:1 on the theme’s ANSI black. [W3C contrast calculation](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html)

| ANSI color | Normal index | Normal ink | Contrast | Bright index | Bright ink | Contrast |
| --- | ---: | --- | ---: | ---: | --- | ---: |
| Black | 0 | `#000000` | 20.58:1 | 8 | `#586D7B` | 5.29:1 |
| Red | 1 | `#B40032` | 6.89:1 | 9 | `#C9003E` | 5.79:1 |
| Green | 2 | `#00672C` | 6.92:1 | 10 | `#007634` | 5.65:1 |
| Yellow | 3 | `#7A5D00` | 6.07:1 | 11 | `#856100` | 5.55:1 |
| Blue | 4 | `#005E9E` | 6.65:1 | 12 | `#0069A2` | 5.81:1 |
| Magenta | 5 | `#823D93` | 6.78:1 | 13 | `#982B9B` | 6.53:1 |
| Cyan | 6 | `#006971` | 6.32:1 | 14 | `#007278` | 5.60:1 |
| White | 7 | `#6D767C` | 4.54:1 | 15 | `#757575` | 4.52:1 |

### Theme values and appearance changes

Each resolved terminal theme exposes **24 opaque sRGB colors**. `TerminalTheme` carries one `Terminal.Palette` for the 18 core colors and six `Terminal.RGB` values, `cursor`, `cursorForeground`, `selection`, `selectionForeground`, `match` and `currentMatch`. Each RGB component is an 8-bit sRGB value. The two foregrounds are optional. A theme that leaves one out gets black or white, whichever contrasts more with its cursor or selection, so a theme that changes only its background and cursor keeps both readable. The two match colors are optional too, and [find](find.md#colors) derives each one a theme leaves out from its yellow. The built-in themes leave all four out.

| Values | Use |
| --- | --- |
| Default foreground and background | Resolve cells that inherit text or background colors, and answer OSC 10 and 11 queries. |
| 16 ANSI colors in index order | Slots 0–7 supply normal colors and 8–15 supply bright colors. Use each slot for indexed foreground, indexed background and the corresponding OSC 4 reply. |
| Cursor and cursor foreground | Fill block, bar and underline cursors and an unfocused block's outline with the cursor color. Redraw a monochrome glyph under a block in the cursor foreground. |
| Selection and selection foreground | Cover whole selected cells in the selection color and draw selected text in the selection foreground. Inside a selection, use the selection foreground for the cursor and the selection color for a block’s glyph. This keeps the cursor visible where the two highlights meet. |
| Match and current match | Cover find's matches and its current match, with black or white text, whichever contrasts more. |

The opaque backing serves the key row and Latest under Reduce Transparency. The key row’s dividers take the default foreground at 30% opacity, so they keep their contrast on whatever the glass shows. The terminal view uses the same 24-color contract in every app.

### Colors a program sets

A program can replace the default foreground, background, cursor and any of the 256 indexed colors with OSC 4, 10, 11 and 12. Its colors replace the theme's in drawing and in query replies until it restores them, and the theme supplies the rest. The program's background fills the view's whole frame, including the safe areas, the space below the last full row and an IME preview. Text in the IME preview uses the program's foreground. Selection, the key row and Latest stay on the theme, so the view's own controls look the same under any program.

A block cursor redraws its glyph in the theme's cursor foreground. Once a program sets the cursor color, the glyph takes black or white, whichever contrasts more with that cursor.

When an inline navigation bar overlaps the terminal view, the view sets the bar's color scheme to match the canvas below it, so its title stays readable over either background. A bar over the app's own background keeps the app's scheme. While the canvas runs along the window's top edge beneath the status bar, as it does when the sample app hides its navigation bar while the shell runs, the view asks for the status bar style that contrasts with the canvas, so the clock stays readable over either background, including the iPhone Duo's vertical bar beside the grid. Otherwise the status bar belongs to the app. Under a navigation bar it follows the bar's scheme, and below an app's own header it keeps the app's style. A full-size Mac window toolbar over the view takes the canvas's appearance the same way, so the program's canvas runs beneath its title, window buttons and items. Beside a split view's sidebar, the sidebar's toolbar items keep the window's appearance. Where AppKit keeps the title over the canvas on the window's appearance, as a SwiftUI window's split view does under its default toolbar background, or carries the canvas's appearance onto the sidebar's items, the toolbar keeps the window's appearance and the canvas stops beneath it. The strip under the bar then takes the theme's background, or the window's when the theme matches the canvas.

On a system appearance change or a user theme edit, apply one resolved palette to the terminal’s query state and to the view. Present the new colors together on the next frame. Keep the viewport, selection, cursor, composition, layout and glyph atlas in place. Previously received rows resolve their default and indexed colors under the new palette. Explicit RGB values retain the program’s chosen colors, and color emoji retain their own pixels. A settled, nonblinking prompt needs one presentation for the change, zero parser work, zero new glyph uploads and zero subsequent idle frames.

## Ember, a custom theme

An app can replace the palette and keep the built-in type and grid. Ember is a warm palette an app could supply. Default text reaches 13.80:1 and selected text 5.22:1. Its ANSI colors are in the next table.

| Token | sRGB value |
| --- | --- |
| Default foreground / background | `#EEE4D6` / `#1C1A18` |
| Cursor / glyph under block | `#F0D9B4` / `#1C1A18` |
| Selected background / text | `#78634E` / `#FFF4E1` |

## Dark and Ember ANSI colors

| ANSI color | SGR normal / bright | Dark normal | Dark bright | Ember normal | Ember bright |
| --- | --- | --- | --- | --- | --- |
| Black | 30 / 90 | `#0B1016` | `#8697A4` | `#12110F` | `#978C80` |
| Red | 31 / 91 | `#FF6F74` | `#FF9793` | `#DE8676` | `#F0A493` |
| Green | 32 / 92 | `#74D392` | `#9CE7A3` | `#A6BD89` | `#BFDAA1` |
| Yellow | 33 / 93 | `#F0B73F` | `#FFD476` | `#DDB278` | `#F4CF93` |
| Blue | 34 / 94 | `#6EB7FF` | `#A9CFFF` | `#98ABD0` | `#B5C9E8` |
| Magenta | 35 / 95 | `#C598F0` | `#D8B6FF` | `#C99DAF` | `#E3B9C9` |
| Cyan | 36 / 96 | `#33CBDC` | `#6EE8EF` | `#88B9B0` | `#A6D4CB` |
| White | 37 / 97 | `#C1CDD4` | `#F4F7F9` | `#CFC2AD` | `#F8EEDD` |

Use the same colors for the corresponding SGR background indexes. ANSI black is available to programs for deliberate black text or fills. Shell output often uses bright black for secondary text. Both built-in themes keep index 8 readable in that role at 5.66:1 in Dark and 5.29:1 in Light. The 80-column, 256-color Codex recording also puts the default foreground on an index-8 background. Its prompt band reaches only 2.48:1 and 2.37:1 respectively. With these foregrounds and canvases, the best equal contrast for those two uses is 3.75:1 in Dark and 3.54:1 in Light. Keep one faithful color per ANSI slot. For the production Codex workflow, check the actual truecolor background received from the PTY against the displayed ink.

Underlines take SF Mono's own position and thickness, rounded up to whole pixels: 2 pixels on a 2× Mac and a 3× iPhone, and 1 on a 1× display. A double underline is two lines half as thick that bound a band below the underline's top, and a curly one waves once per cell across that same band, so both stay inside their row. Dotted underlines are square dots, each one stroke wide and a stroke apart on whole pixels, so every gap matches even where a cell's advance isn't whole pixels. Dashed ones clear the middle third of every column, so each dash bridges two cells rather than sitting under one like an underscore. Each runs on unbroken from cell to cell. SGR 58 colors the underline. Without it, and under selection or a block cursor, the underline takes the text's ink. Strikethrough crosses the middle of the x-height. An overline clears the ascenders by the gap the underline leaves below the baseline, so it reads with its own row rather than as an underline of the row above.

Use a 0.70 blend of foreground over background for SGR 2 dim text. In the real-PTY Codex composer, the dim placeholder measures 4.72:1 in Light (`#616D77` on `#F0F2F3`) and 5.73:1 in Dark (`#ACB5BB` on `#2F3840`). Dim applies to the glyph and to its underline, overline and strikethrough.

SGR 5 blinking text fades its glyph, underline, overline and strikethrough out and back in on a 1.2 s cycle: shown for 0.5 s, a 0.2 s ease out, hidden for 0.3 s and a 0.2 s ease in. That is 50 blinks a minute, slower than the 150 ECMA-48 allows for slow blink. Backgrounds, inverse paper, selection and the cursor hold still, and a block cursor keeps its glyph. Every terminal view follows one clock, so all blinking text fades together. With Reduce Motion, blinking text stays shown.

SGR 8 concealed text keeps its cells, background, selection and cursor and draws no glyph, underline, overline or strikethrough. VoiceOver reads it as blank, as a sighted reader sees it. Copy keeps its characters, so selecting and copying reveals it as in other terminals, with or without VoiceOver.

## Native surfaces and motion

The Mac images show active AppKit title bars on macOS 27.2.1. The iPhone images show the packaged app on the iPhone Duo simulator with the English software keyboard and predictions off. [Key row captures](keyboard-capsule.png)

Shell output and Vim content in the images are examples. When an app embeds the view, it supplies the surrounding window and navigation controls. Use system materials for the title bar, key row and edit menu. Respect Reduce Transparency with the opaque backing. The Metal grid uses solid cell colors. [Glass in Thrush](glass.md) specifies the key row and Latest materials and shows why the grid stays opaque.

| Moment | Behavior |
| --- | --- |
| Type and move the cursor | Apply the shell’s echoed character and cursor from the same displayed generation. A block occupies the cell and redraws its glyph in the cursor foreground. A bar sits on the leading edge. An underline sits at the cell bottom. The latter two are 2 pt thick. While keystrokes go elsewhere, a block becomes a 1 pt outline just inside its cell and its glyph keeps its own colors. On Mac that's while another window, app or view takes them, and on iPhone while the terminal's input isn't first responder, as with the keyboard down, or its scene isn't active. It follows the focus a program hears through mode 1004, and bars and underlines keep their shape. On Mac the terminal takes the keyboard as its window opens or becomes key while no view in it holds the keyboard, so a person can type at once, a field the app focused keeps it, and of two terminals in a window the first takes it. While the terminal takes typing, its cursor blinks like a classic terminal cursor, once a second. It's shown for 0.5 s and hidden for 0.5 s, and each switch lands in one frame. A keystroke or a move shows it solid and starts the cycle again. It holds steady while it doesn't take typing, when the program asks for a steady shape, under Prefer Non-Blinking Cursor and when the app passes `blinksCursor: false`. Position and shape change on the next requested frame, without interpolation. The images show a steady cursor. |
| Select and copy | On Mac and with a pointer on iPhone, drag for a character range, double-click for a word or triple-click for a line and drag on by words or lines, or Shift-click to extend the selection. On iPhone, long-press to select a word and drag on by characters either side of it. Cell edges define the highlight. Native iOS handles expand or contract the range and the system edit menu anchors to it on release. Use the native selection tint for handles and the specified colors for selected cells. Copy omits soft-wrap breaks and retains hard line breaks. The accessibility selection uses the same logical range. |
| Open a link | A link is the text a program marks with OSC 8, every visible cell with its number, so a link that wraps or is redrawn across rows acts as one. An `http` or `https` address a program prints as plain text is a link too. It runs to the next space or to a character an address can’t hold, such as a quote or an angle bracket, and on across rows the program wrapped, but never past a line break. Punctuation that ends a sentence and a closing bracket it doesn’t open are left out, so `(see https://example.com).` links `https://example.com`. An address the program may have cut short isn’t a link: one that runs into a border, an ellipsis or another symbol, or that fills a full-screen program’s row without wrapping on, as in less or a tmux pane. Text in a program’s own link stays that link. With a pointer, on Mac and in a browser that can hover, a link shows nothing at rest. On a touch screen, where nothing else shows it’s there, it carries a dashed underline at half the strength of its underline color, each dash bridging two cells so the line keeps the grid’s rhythm, and an underline the program draws itself takes its place. An engaged link’s underline turns solid in the text’s full ink, and a pressed link lays a faint wash of the theme’s ink over its cells. On Mac, ⌘-click opens it on release over the same link, even while a program tracks the mouse. Holding ⌘ over it engages the whole link and shows the pointing hand, and resting the pointer shows the destination as a tooltip. In a browser, a web or app link under a mouse is a link of the page’s own over the link’s cells, so the browser shows where it goes and its menu offers to open or copy it. ⌘-click, or Control-click off Apple’s platforms, opens it in a new tab on release over the same link, and a middle click opens it unless the program takes the press. The browser decides how an app link reaches its app, and a file link or one Thrush only copies isn’t a link of the page’s. On a touch screen, a tap opens a web or app link in a new tab without raising or lowering the keyboard, unless the program tracks taps. A browser app that passes `onLink` opens each of these links itself in place of the new tab, and gets the click that asked. On iPhone, a tap on its cells opens it without raising or lowering the keyboard, unless the program tracks taps, and a finger on it shows it pressed until the finger lifts, slides off or scrolls. `http` and `https` open through SwiftUI’s `openURL`. Any other link asks first, in an alert titled with its destination that offers Open for a link an app can take, Copy Link or Copy Path, and Cancel, and stays pressed until the alert closes. Thrush never opens a `file` link, whose host may be another machine. An `http` or `https` link opens only with a plain host: an ASCII name, a dotted quad or an IPv6 address in brackets, and an optional port. One with a user before `@`, an escape, a Unicode name or another way to write a number only copies, and so does any link with a backslash, a control or a direction mark, since a browser and the system could read it as different places. A long press on iPhone lifts just the link’s cells into its menu, titled with its destination: Open Link, Copy Link or Copy Path, and Share. Its place in the grid stays empty until the menu closes and the copy settles back into it. A destination reads as written in visible ASCII, with anything else, spaces included, as percent escapes, so no lookalike letter, control or direction mark can disguise it, and its middle cut past 160 characters. A file link reads as its path, which it only copies, so rg’s `%2B` reads as `+`. A right-click on Mac that the program doesn’t take puts Open Link and Copy Link or Copy Path above Copy, Paste and Select All. Opening never sends input, moves the viewport or clears the selection. VoiceOver lists the visible links in the Links rotor, read by their text with the destination as the hint. |
| Read earlier output | Use native scrolling and deceleration in normal-screen history. Preserve the visible logical line when fresh bytes arrive. Show the system scroll indicator and a **Latest** button while away from the latest, with a 44 pt minimum hit target on iPhone. Return to the latest on activation. Hide the control at the latest, which on the alternate screen is everywhere. |
| Open the keyboard | Tapping the terminal brings up the keyboard with the key row floating above it. Esc, Ctrl, Tab, the four arrows and Hide Keyboard each receive at least a 44 × 44 pt hit target. A tap on Ctrl arms Control for the next key and raises a chooser that offers Option or Shift instead, and holding Ctrl slides to one. Fill the armed key and its choice in the selection colors and expose the selected state to VoiceOver. Tap the key again to cancel. Clear the latch after use, focus loss or detachment. Typing, character composition, paste and a hardware keyboard share the same viewport. In a browser on a touch screen, the view floats the same row above the soft keyboard once the keyboard lands, or a moment after focus with a hardware keyboard, and the grid fits above it. Where Safari pans the page to keep the cursor above the keyboard, the grid keeps its rows and starts at the top of what shows. A tap arms a modifier or picks one from the chooser, and Hide Keyboard ends input. Where the keyboard leaves the grid no line above the row, as in landscape under Safari’s bars, the row stays away and the browser pans to the cursor as it does on any page. An app that draws keys of its own turns the row off, and the grid fits above the keyboard alone. |
| Move with the keyboard | The terminal, key row and keyboard move together on the keyboard’s own curve, whether it rises, hides, turns with the device or changes height for predictions, emoji or a hardware keyboard. The grid is the rows that fit above the keyboard, so each change sends one resize with the same columns as the keyboard starts to move. A prompt on the bottom row rides the key row’s top edge the whole way, and a prompt higher up stays where it is. Rows the rise sends to history are a swipe away, and hiding the keyboard brings them back with no empty band and no Latest. A full-screen program redraws its whole page above the keyboard. The terminal moves inside the keyboard’s own animation, so it follows the keyboard however the system moves it, Reduce Motion included. |
| Put the keyboard away | Hide Keyboard on the key row ends input and clears the latch. Swiping through history scrolls it and leaves the keyboard up. |
| Rotate | Let the system transition coordinator move the view and its controls. Keep the visible logical row or the latest anchored as the keyboard turns. Send the shell the whole-cell grid the turn ends at as soon as the view can know it, so the round trip runs during the turn, and show it with its frame when the turn ends, at its completion or after its duration, whichever comes first. With the keyboard up, UIKit can give the keyboard its new height before the turn begins, and can hide it for the turn and show it again after, so a turn can send one resize with the same columns before the new grid and one after it. Preserve glyph proportions throughout the turn, including while the previous drawable is visible. Draw the new grid at the destination scale. With Reduce Motion, update geometry directly. |
| Settle | Stop requesting Metal frames when the last change is presented. System menu, key-press and key row animations belong to the native views. A settled or backgrounded terminal requests zero further frames. Visible blinking text requests frames only during its fades, at up to 60 Hz, and none while it is fully shown or hidden, while the view is hidden or suspended, or with Reduce Motion. Keep the first-echo presentation time independent of the app's transitions. |

## Rendering

- Use the system monospaced face. Ask Core Text for the digit advance at the chosen size. Snap boundaries from cumulative advances to backing pixels. Keep incomplete columns and rows in the trailing and bottom padding. The listed sizes are defaults, and an app's size replaces them. Recompute advances, baselines and grid size when the text size or the Dynamic Type size changes or the view moves to a display with a different scale, and send the shell the new grid as for any resize. Dynamic Type stops at the largest standard size because the accessibility sizes leave too few columns to run a shell. At 17 pt the narrowest iPhones keep 33 columns in portrait and the Duo keeps 34 × 27 in portrait and 54 × 19 in landscape. The first accessibility size would leave the narrowest iPhones 28 columns in portrait, and the largest would leave 15.
- Shape **A翼🐦Z** into six terminal columns. The ideograph spans two cells and the Unicode 11 bird emoji spans two. Core Text supplies the CJK fallback and Apple Color Emoji glyph. Keep the emoji’s intrinsic color and extend a selection through both halves of a wide character.
- The Mac images use a 670 × 470 pt window, a 40 pt compact toolbar over a 670 × 430 pt content area that fits 80 × 24 cells. On the iPhone Duo, iOS 27.2's vertical status bar takes an 84 pt trailing safe area in the 466 × 678 pt portrait window and leaves no top inset, so the grid's first row sits 8 pt below the top edge. With the keyboard down, the grid runs the window’s height, 45 × 36 cells. The keyboard covers the bottom 265 pt, from y = 413 pt, and the key row’s capsule runs from y = 353 to 401 pt, so with the keyboard up the grid is the 45 × 18 cells that fit above the capsule. Landscape hides the status bar and puts the camera at the bottom trailing corner of the 678 × 466 pt window, where UIKit keeps the 84 pt trailing safe area and none on the leading side. The grid follows the safe area rather than mirroring that inset, which would give up 11 of 71 columns, and the canvas runs beneath the inset to the edge. The grid holds 71 × 25 cells with the keyboard down. The keyboard covers the bottom 193 pt, from y = 273 pt, and the capsule runs from y = 229 to 265 pt, so with the keyboard up the grid is 71 × 11 cells. The keyboard spans the window in both. With the keyboard down, the grid runs on to the view's bottom edge, and its 8 pt inset and any incomplete row lie under the home indicator. At runtime, the keyboard layout guide, which the key row rides, measures what the keyboard covers, and with a hardware keyboard that's the key row alone. [Scrolling](scrolling.md#the-inset)
- Draw box-drawing characters, the lines from U+2500 to U+257F, the block elements from U+2580 to U+259F and the braille patterns from U+2800 to U+28FF, from the cell's own pixels rather than the font's glyphs, so lines meet their neighbors, blocks fill their share of the cell with no seam and braille's dots keep one spacing at any scale. Light lines are as wide as the font's `│` and heavy lines twice that. [Box-drawing characters](../rendering.md#box-drawing-characters)
- Keep marked text local to the input view, anchor it at the cursor, and send only the single committed string. Expose accessible terminal lines, selections, modifier state and the return-to-latest action through each platform's accessibility API.

Sign-off compares the palette, cell boundaries, cursor foreground and baseline placement against captures of the running Mac and iPhone views. Keyboard timing, VoiceOver, physical-device legibility and idle-frame counts are checked in the running apps.
