# Emoji clusters

A flag, a skin tone, a family or ❤️ is one character to the person reading it and to the programs that print it. Thrush prints each as one cluster two columns wide and draws it as one glyph, on Mac, iPhone and the web. A program that counts it as two columns, such as Claude Code, Codex, Copilot CLI or Neovim, finds its cursor, table borders and wrapped lines where it put them.

## 1. What programs count

Programs size text with a width library, and the libraries agree. Each number is the columns a source gives the text.

| Text | The reference with Unicode 11 | The reference with its graphemes addon | string-width 9, Bun | Rust unicode-width (Codex) | Python wcwidth | Neovim | fish, libc | Thrush |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 🇯🇵 flag | 2 in two cells | 2 | 2 | 2 | 2 | 2 | 2 | 2 |
| 👍🏽 skin tone | 4 | 2 | 2 | 2 | 2 | 2 | 2, 4 | 2 |
| 👨‍👩‍👧 family | 6 | 2 | 2 | 2 | 2 | 2 | 6 | 2 |
| ❤️ ⚠️ ©️ | 1 | 2 | 2 | 2 | 2 | 2 | 2, 1 | 2 |
| 1️⃣ keycap | 1 | 2 | 2 | 2 | 2 | 1 | 2, 1 | 2 |
| 🫠 🩷 🪿 (Unicode 14 and 15) | 1 | 1 | 2 | 2 | 2 | 2 | 2 | 2 |
| 🇯 lone, 🇯🇵🇯 three | 1, 3 | 1, 3 | 2, 4 (Bun 1, 3) | 1, 3 | 2, 4 | 2, 4 | 1, 3 | 1, 3 |
| a + VS16, → + VS16 | 1 | 2 | 1 | 1 | 1 | 1 | 2, 1 | 1 |
| \| + 🏽 | 3 | 2 | 3 | 3 | 3 | 1 | 1, 3 | 3 |
| a + ZWJ + 👩 | 3 | 2 | 3 | 3 | 1 | 3 | 3 | 3 |

Every modern library counts a recommended emoji sequence as 2, whatever it's made of. Programs that count each scalar on its own, such as bash, zsh and Vim, are the exceptions, and so is fish for joined sequences. Ghostty, kitty, WezTerm and iTerm2 cluster too, so those programs already misplace the cursor after such emoji on the Mac.

## 2. The rule

Thrush always clusters. `DECRQM ?2027` answers 3, permanently set, and `?2027h` and `?2027l` change nothing. Neovim reads 3 as set and Bubble Tea v2 counts graphemes on 1, 2 or 3. Claude Code and Codex never ask. With no mode there's no state to keep or replay.

A scalar joins the cell before the cursor only when it follows text with no control function between, the same condition a combining mark has, kept across writes. Then:

1. A zero-width scalar joins. A variation selector 16 after a narrow emoji makes the cluster two columns.
2. A regional indicator after a lone regional indicator joins it, and the flag is two columns. A lone one is one column.
3. A skin tone modifier after an emoji joins it and makes it two columns. After anything else it's a wide character of its own.
4. After an emoji ending in a zero-width joiner, an emoji joins, and the cluster keeps the wider of the two widths.
5. Anything else starts a new cell. A variation selector 15 doesn't narrow, and Indic and Hangul print as Unicode 11 widths place them.

"Emoji" here means a narrow emoji, or a wide character in U+2190 to U+2BFF or U+1F000 to U+1FFFF, apart from regional indicators and skin tones. "Narrow emoji" is one new value in the width table: a narrow scalar that Unicode gives an emoji presentation sequence. There are 213, such as ❤ ⚠ © ☝ 🏳 and the keycap bases `#`, `*` and `0` to `9`. `ColumnWidth.of` reads it as 1.

Every one of the 3,963 fully qualified and 1,029 minimally qualified emoji in Unicode 18's `emoji-test.txt` prints as one cluster two columns wide under these rules.

### Widths

Widths stay Unicode 11's, as the reference counts them, with one change: every scalar in U+1F000 to U+1FFFF that Unicode 18 makes wide is wide. That's 137 scalars, 135 of them emoji the Unicode 11 table counts as one column, such as 🫠 🩷 🪿 and 🫩, which every library counts as 2. Outside that plane the widths are Unicode 11's.

`generate-widths.mjs` reads the pinned reference's Unicode 11 provider and Unicode 18's `EastAsianWidth.txt` and `emoji-variation-sequences.txt`, fetched and checked against their SHA-256.

## 3. Printing a cluster

Plain text keeps the fast path. `TextScanner` ends a run of text at a regional indicator, a skin tone modifier and the first glyph after a zero-width joiner, and marks each `mayJoin`, so it prints on its own like a combining mark. `Screen` gives it back its width from the table and asks the row for `width(joining:)`, which reads the cell before the cursor (its first scalar, its width and its cluster's last scalar) and returns the width the character takes once the scalar joins it, or nil when the scalar starts a character of its own. `mayJoin` lives only on a decoded glyph, never in a stored cell.

The loop that prints a run still joins a combining mark to the character before the cursor itself. A variation selector 16 and each glyph marked `mayJoin` go to `print` for one scalar, which `join`s it to that character when `width(joining:)` says it joins and otherwise `place`s it in a cell of its own. A character that widens is placed again with its whole cluster. `print` and `place` stay out of line, so the browser's module carries one copy of each.

A cluster that grows to two columns prints as a wide character at its column would.

- Mid-row, its cell becomes wide, the cell after becomes its continuation, blanking half of any wide character there, and the cursor moves one more column. In insert mode the row shifts one more column.
- At the last column with autowrap on, the narrow base is blanked and the whole cluster prints wide at the start of the next row, which is marked wrapped. The cursor ends at column 2.
- At the last column with autowrap off, the scalar that would widen it is dropped and the cell stays as it was, as a wide character is dropped there.
- Printing over either half of a cluster blanks the other half, as it does for any wide character.

So a stored cell never widens when it's printed again.

## 4. Replay

`reprint` already writes a cluster's whole text, so printing it again joins it again. Two cells that a control function kept apart, such as 🇯 and 🇵 printed with a color change between, would join if printed side by side. So the replay ends the text run before any cell that `joinsPrevious(at:)` says would join the cell before it, as it does before a lone combining mark. That predicate asks the same `width(joining:)` printing does, so the two can't drift. A cell whose text is one UTF-8 byte is ASCII and never joins, so the replay skips the question for it.

## 5. Drawing

`RowBuilder` keys a cluster's glyph by its text and gives it the cell's two columns, so Core Text and the browser's canvas shape each flag, tone and family as one glyph.

## 6. Proving it

Two witnesses write the expectations, both from the pinned reference.

- Unicode 11 for the 400 streams and every function and program case outside clusters. The streams' emoji sequences became stand-ins with the same bytes, cells and random draws, such as two wide emoji or two emoji a zero-width non-joiner keeps apart, so they keep testing what they did.
- `@xterm/addon-unicode-graphemes` 0.4.0, pinned, for the cases that name it: 30 function cases, 100 cluster streams (seeds 401 to 500) and the Claude Code recording. Its tables are Unicode 15's, so no case prints an emoji newer than that.

The function cases cover each rule, the last column with autowrap on and off, a pending wrap, insert mode, printing over either half, splits by a color change, a cursor move and a write boundary, lone and three regional indicators, REP after a cluster, and `DECRQM ?2027`. The cluster streams mix words, wide text, flags, tones, families, keycaps and combining clusters. Each difference from the addon is listed with its reason in `ReferenceDefects.json`. The addon widens a cluster in insert mode over the next character instead of shifting the row again, and doesn't know mode 2027.

The `claude-emoji` recording has a person type 🇺🇸 👍🏽 👨‍👩‍👧 ❤️ 1️⃣ into Claude Code's prompt, move the cursor across them, and get a Markdown table of emoji back, then resizes the terminal. Claude Code pads table cells by string-width, so any width Thrush gets wrong shows as a broken border. It's one of ThrushBench's recordings.

## 7. Cost

- The width table has 102 pages, three more than Unicode 11 alone needs, for 192 more bytes. The Unicode 18 widths add no pages.
- Only regional indicators, skin tones and the glyph after a zero-width joiner leave the fast path, besides the combining marks that always have.
- ThrushBench's shell recording takes 0.8% more instructions and its wide text 1.0%. Vim, Codex and the synthetic workloads stay within 0.2%.
- Clusters add no bytes to the gzipped page that shows a terminal.
