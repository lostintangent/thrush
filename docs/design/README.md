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

Text stays readable wherever the theme chose its color or its background's. A program that asks for bright white on blue, as a powerline prompt does, chose the pair by name, and the theme chose what each name looks like. Where text and the background under it contrast by less than 4.5:1, WCAG's level for body text, the text takes black or white, whichever contrasts more with the background. In Light, bright white on blue draws white rather than a gray at 1.4:1, and in Dark, white on the palette's light blue draws black. Text on the theme's own background draws as the theme chose, since both palettes keep every color at 4.5:1 or more against it, but for Dark's black, which is the background's own shade. A program's own pair, colors it gave as RGB or from the 240 standard colors past the ANSI ones, or slots it set with OSC 4, 10 or 11, draws exactly as it chose. So does text in its background's own color, which the program meant hidden, and the shapes programs build bars from, such as powerline separators and block elements, whose color joins one background to the next. Underlines, strikethroughs and overlines that take the text's color follow it.

When an inline navigation bar overlaps the terminal view, the view sets the bar's color scheme to match the canvas below it, so its title stays readable over either background. A bar over the app's own background keeps the app's scheme. While the canvas runs along the window's top edge beneath the status bar, as it does when the sample app hides its navigation bar while the shell runs, the view asks for the status bar style that contrasts with the canvas, so the clock stays readable over either background, including the iPhone Duo's vertical bar beside the grid. Otherwise the status bar belongs to the app. Under a navigation bar it follows the bar's scheme, and below an app's own header it keeps the app's style. A full-size Mac window toolbar over the view takes the canvas's appearance the same way, so the program's canvas runs beneath its title, window buttons and items. Beside a split view's sidebar, the sidebar's toolbar items keep the window's appearance. Where AppKit keeps the title over the canvas on the window's appearance, as a SwiftUI window's split view does under its default toolbar background, or carries the canvas's appearance onto the sidebar's items, the toolbar keeps the window's appearance and the canvas stops beneath it. The strip under the bar then takes the theme's background, or the window's when the theme matches the canvas.

On a system appearance change or a user theme edit, apply one resolved palette to the terminal’s query state and to the view. Present the new colors together on the next frame. Keep the viewport, selection, cursor, composition, layout and glyph atlas in place. Previously received rows resolve their default and indexed colors under the new palette, and text on the theme's colors keeps its contrast under the new one. Explicit RGB values retain the program’s chosen colors, and color emoji retain their own pixels. A settled, nonblinking prompt needs one presentation for the change, zero parser work, zero new glyph uploads and zero subsequent idle frames.

## Dark ANSI colors

| ANSI color | SGR normal / bright | Dark normal | Dark bright |
| --- | --- | --- | --- |
| Black | 30 / 90 | `#0B1016` | `#8697A4` |
| Red | 31 / 91 | `#FF6F74` | `#FF9793` |
| Green | 32 / 92 | `#74D392` | `#9CE7A3` |
| Yellow | 33 / 93 | `#F0B73F` | `#FFD476` |
| Blue | 34 / 94 | `#6EB7FF` | `#A9CFFF` |
| Magenta | 35 / 95 | `#C598F0` | `#D8B6FF` |
| Cyan | 36 / 96 | `#33CBDC` | `#6EE8EF` |
| White | 37 / 97 | `#C1CDD4` | `#F4F7F9` |

Use the same colors for the corresponding SGR background indexes. ANSI black is available to programs for deliberate black text or fills. Shell output often uses bright black for secondary text. Both built-in themes keep index 8 readable in that role at 5.66:1 in Dark and 5.29:1 in Light. Keep one faithful color per ANSI slot. As backgrounds these pastels are too light for white text, which reads at 1.7 to 2.5:1 on them, so white on them [keeps its contrast](#colors-a-program-sets) by drawing black.

Underlines take SF Mono's own position and thickness, rounded up to whole pixels: 2 pixels on a 2× Mac and a 3× iPhone, and 1 on a 1× display. A double underline is two lines half as thick that bound a band below the underline's top, and a curly one waves once per cell across that same band, so both stay inside their row. Dotted underlines are square dots, each one stroke wide and a stroke apart on whole pixels, so every gap matches even where a cell's advance isn't whole pixels. Dashed ones clear the middle third of every column, so each dash bridges two cells rather than sitting under one like an underscore. Each runs on unbroken from cell to cell. SGR 58 colors the underline. Without it, and under selection or a block cursor, the underline takes the text's ink. Strikethrough crosses the middle of the x-height. An overline clears the ascenders by the gap the underline leaves below the baseline, so it reads with its own row rather than as an underline of the row above.

Use a 0.70 blend of foreground over background for SGR 2 dim text. In the real-PTY Codex composer, the dim placeholder measures 4.72:1 in Light (`#616D77` on `#F0F2F3`) and 5.73:1 in Dark (`#ACB5BB` on `#2F3840`). Dim applies to the glyph and to its underline, overline and strikethrough.

SGR 5 blinking text fades its glyph, underline, overline and strikethrough out and back in on a 1.2 s cycle: shown for 0.5 s, a 0.2 s ease out, hidden for 0.3 s and a 0.2 s ease in. That is 50 blinks a minute, slower than the 150 ECMA-48 allows for slow blink. Backgrounds, inverse paper, selection and the cursor hold still, and a block cursor keeps its glyph. Every terminal view follows one clock, so all blinking text fades together. With Reduce Motion, blinking text stays shown.

SGR 8 concealed text keeps its cells, background, selection and cursor and draws no glyph, underline, overline or strikethrough. VoiceOver reads it as blank, as a sighted reader sees it. Copy keeps its characters, so selecting and copying reveals it as in other terminals, with or without VoiceOver.

## Native surfaces and motion

Shell output and Vim content in the images are examples. When an app embeds the view, it supplies the surrounding window and navigation controls. Use system materials for the title bar, key row and edit menu. Respect Reduce Transparency with the opaque backing. The Metal grid uses solid cell colors. [Glass in Thrush](glass.md) specifies the key row and Latest materials and shows why the grid stays opaque.

| Moment | Behavior |
| --- | --- |
| Type and move the cursor | Apply the shell’s echoed character and cursor from the same displayed generation. A block occupies the cell and redraws its glyph in the cursor foreground. A bar sits on the leading edge. An underline sits at the cell bottom. The latter two are 2 pt thick. While keystrokes go elsewhere, a block becomes a 1 pt outline just inside its cell and its glyph keeps its own colors. On Mac that's while another window, app or view takes them, and on iPhone while the terminal's input isn't first responder, as with the keyboard down, or its scene isn't active. It follows the focus a program hears through mode 1004, and bars and underlines keep their shape. On Mac the terminal takes the keyboard as its window opens or becomes key while no view in it holds the keyboard, so a person can type at once, a field the app focused keeps it, and of two terminals in a window the first takes it. While the terminal takes typing, its cursor blinks like a classic terminal cursor, once a second. It's shown for 0.5 s and hidden for 0.5 s, and each switch lands in one frame. A keystroke or a move shows it solid and starts the cycle again. It holds steady while it doesn't take typing, when the program asks for a steady shape, under Prefer Non-Blinking Cursor and when the app passes `blinksCursor: false`. Position and shape change on the next requested frame, without interpolation. The images show a steady cursor. |
| Type with Option, drop and paste | On Mac, Option types é and ∂ through the text system, as in any Mac app. An app that passes `optionAsMeta` makes the left, the right or both Option keys Meta instead, so Option-B sends Escape and B, or Alt in a kitty report when the program asks for one, and dead keys on that side are Meta too. The other Option key keeps typing. Dropping files on the terminal types their paths as one bracketed paste, each followed by a space and in single quotes when a shell would read anything in it specially, and the terminal takes the keyboard. Dropped text pastes as ⌘V does. A paste or dropped text holding a line break, while the program hasn't turned bracketed paste on, would run each line as if typed, so it waits for the answer of the app's `confirmPaste` when the app passes one. iPhone hardware keyboards and the browser view keep Option for typing. |
| Select and copy | On Mac and with a pointer on iPhone, drag for a character range, double-click for a word or triple-click for a line and drag on by words or lines, or Shift-click to extend the selection. On iPhone, long-press to select a word and drag on by characters either side of it. A drag held past the top or bottom of the rows scrolls history, faster the further past it goes, as [scrolling](scrolling.md) describes. Cell edges define the highlight. Native iOS handles expand or contract the range and the system edit menu anchors to it on release. Use the native selection tint for handles and the specified colors for selected cells. Copy omits soft-wrap breaks and retains hard line breaks. A copy lights the selected text up in the selection foreground and lets it settle back over 0.45 s, so a person sees what went to the pasteboard. It only fades, so it plays with Reduce Motion too. The accessibility selection uses the same logical range. |
| Open a link | A link is the text a program marks with OSC 8, every visible cell with its number, so a link that wraps or is redrawn across rows acts as one. An `http` or `https` address a program prints as plain text is a link too. It runs to the next space or to a character an address can’t hold, such as a quote or an angle bracket, and on across rows the program wrapped, but never past a line break. Punctuation that ends a sentence and a closing bracket it doesn’t open are left out, so `(see https://example.com).` links `https://example.com`. An address the program may have cut short isn’t a link: one that runs into a border, an ellipsis or another symbol, or that fills a full-screen program’s row without wrapping on, as in less or a tmux pane. Text in a program’s own link stays that link. With a pointer, on Mac and in a browser a mouse last moved over, a link shows nothing at rest. Under a finger, on iPhone and in a browser a finger or pen last touched, where nothing else shows it’s there, it carries a dashed underline at half the strength of its underline color, each dash bridging two cells so the line keeps the grid’s rhythm, and an underline the program draws itself takes its place. An engaged link’s underline turns solid in the text’s full ink, and a pressed link lays a faint wash of the theme’s ink over its cells. On Mac, ⌘-click opens it on release over the same link, even while a program tracks the mouse. Holding ⌘ over it engages the whole link and shows the pointing hand, and resting the pointer shows the destination as a tooltip. In a browser, a web or app link under a mouse is a link of the page’s own over the link’s cells, so the browser shows where it goes and its menu offers to open or copy it. ⌘-click, or Control-click off Apple’s platforms, opens it in a new tab on release over the same link, and a middle click opens it unless the program takes the press. The browser decides how an app link reaches its app, and a file link or one Thrush only copies isn’t a link of the page’s. On a touch screen, a tap opens a web or app link in a new tab without raising or lowering the keyboard, unless the program tracks taps. A browser app that passes `onLink` opens each of these links itself in place of the new tab, and gets the click that asked. On iPhone, a tap on its cells opens it without raising or lowering the keyboard, unless the program tracks taps, and a finger on it shows it pressed until the finger lifts, slides off or scrolls. `http` and `https` open through SwiftUI’s `openURL`. Any other link asks first, in an alert titled with its destination that offers Open for a link an app can take, Copy Link or Copy Path, and Cancel, and stays pressed until the alert closes. Which links open, which only copy and how a destination reads come from its URI, as [the emulator design](../emulator.md#the-viewport) explains. A long press on iPhone lifts just the link’s cells into its menu, titled with its destination: Open Link, Copy Link or Copy Path, and Share. Its place in the grid stays empty until the menu closes and the copy settles back into it. A right-click on Mac that the program doesn’t take puts Open Link and Copy Link or Copy Path above Copy, Paste and Select All. Opening never sends input, moves the viewport or clears the selection. VoiceOver lists the visible links in the Links rotor, read by their text with the destination as the hint. |
| Read earlier output | Scroll history with native scrolling, deceleration and the system scroll indicator, and show **Latest** while away from the latest, with a 44 pt minimum hit target on iPhone. [Scrolling](scrolling.md) gives every case. |
| Open the keyboard | Tapping the terminal brings up the keyboard with the key row floating above it. [Glass in Thrush](glass.md) specifies its keys and the modifier chooser. Hide Keyboard ends input, and swiping through history leaves the keyboard up. Typing, character composition, paste and a hardware keyboard share the same viewport. In a browser on a touch screen, the view floats the same row above the soft keyboard once the keyboard lands, or a moment after focus with a hardware keyboard, and the grid fits above it. Where Safari pans the page to keep the cursor above the keyboard, the grid keeps its rows and starts at the top of what shows. A tap arms a modifier or picks one from the chooser, and Hide Keyboard ends input. Where the keyboard leaves the grid no line above the row, as in landscape under Safari’s bars, the row stays away and the browser pans to the cursor as it does on any page. An app that draws keys of its own turns the row off, and the grid fits above the keyboard alone. |
| Move with the keyboard | The terminal, key row and keyboard move together inside the keyboard’s own animation, so the terminal follows it however the system moves it, Reduce Motion included. The grid is the rows that fit above the keyboard, as [Resize](scrolling.md#resize) explains. |
| Rotate | Let the system transition coordinator move the view and its controls, and keep the visible line or the latest in place, as [Resize](scrolling.md#resize) explains. Preserve glyph proportions throughout the turn, including while the previous drawable is visible. Draw the new grid at the destination scale. With Reduce Motion, update geometry directly. |
| Settle | A settled or backgrounded terminal requests no frames, and blinking text requests them only while it fades, as [rendering](../rendering.md) explains. System menu, key-press and key row animations belong to the native views. |

## Rendering

- Use the app's font family, or the system monospaced face by default. Ask Core Text for the digit advance at the chosen size. Snap boundaries from cumulative advances to backing pixels. Keep incomplete columns and rows in the trailing and bottom padding. The listed sizes are defaults, and an app's size replaces them. Recompute advances, baselines and grid size when the text size or the Dynamic Type size changes or the view moves to a display with a different scale, and send the shell the new grid as for any resize. Dynamic Type stops at the largest standard size because the accessibility sizes leave too few columns to run a shell. At 17 pt the narrowest iPhones keep 33 columns in portrait and the Duo keeps 34 × 27 in portrait and 54 × 19 in landscape. The first accessibility size would leave the narrowest iPhones 28 columns in portrait, and the largest would leave 15.
- Shape **A翼🐦Z** into six terminal columns. The ideograph spans two cells and the Unicode 11 bird emoji spans two. Core Text supplies the CJK fallback and Apple Color Emoji glyph. Keep the emoji’s intrinsic color and extend a selection through both halves of a wide character.
- The Mac images use a 670 × 470 pt window, a 40 pt compact toolbar over a 670 × 430 pt content area that fits 80 × 24 cells. On the iPhone Duo, iOS 27.2's vertical status bar takes an 84 pt trailing safe area in the 466 × 678 pt portrait window and leaves no top inset, so the grid's first row sits 8 pt below the top edge. Landscape hides the status bar and puts the camera at the bottom trailing corner of the 678 × 466 pt window, where UIKit keeps the 84 pt trailing safe area and none on the leading side. The grid follows the safe area rather than mirroring that inset, which would give up 11 of 71 columns, and the canvas runs beneath the inset to the edge. With the keyboard down, the grid runs on to the view's bottom edge, and its 8 pt inset and any incomplete row lie under the home indicator. With it up, the grid is the rows that fit above the key row, as [the inset](scrolling.md#the-inset) explains. The Dark table gives each grid.
- Draw box-drawing characters, block elements and braille from the cell's own pixels rather than the font's glyphs, as [box-drawing characters](../rendering.md#box-drawing-characters) explains.
- Keep marked text local to the input view, anchor it at the cursor, and send only the single committed string. Expose accessible terminal lines, selections, modifier state and the return-to-latest action through each platform's accessibility API.
