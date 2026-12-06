# Styled Swift Vim frames

`vim-swift-dark` and `vim-swift-light` show the same `Prompt.swift` in Vim 9.1, patches 1–1752. The source fits 40 columns including its three-column line-number gutter. Both sessions use the same `styled.vim`, Swift runtime syntax, `laststatus=2`, keyboard input and resize sequence. Vim chooses its own background and syntax colors. The host supplies the foreground, background and 16 ANSI slots from the design. [Theme palettes](../../../../docs/design/README.md)

The recorder sends actual PTY reads into the pinned xterm emulator and returns its browser color replies to Vim. For OSC 11, the dark theme returns `rgb:1313/1d1d/2727` and the light theme returns `rgb:fbfb/fdfd/fefe`. For OSC 10, they return `rgb:e3e3/eaea/f0f0` and `rgb:2323/3434/4242`. When Vim turns on focus reporting, the reference has no focus, like a browser terminal nobody has clicked, and answers `ESC [ O`. After the replies, the same Vim command in both sessions writes `&background`, `&filetype`, `b:current_syntax` and `&t_Co` to a temporary file. The recorder checks and retains these observations and the hashes of the source and vimrc. The generated recording header reports Vim's measured `vimBackground`.

| Checkpoint | Grid | Zero-based cursor (row, column) | Status row |
| --- | --- | --- | --- |
| Styled Swift buffer | 80 × 24 | (4, 20) | 22 |
| Styled Swift portrait | 45 × 36 | (4, 20) | 34 |
| Styled Swift above keyboard | 45 × 18 | (4, 20) | 16 |
| Styled Swift landscape | 71 × 25 | (4, 20) | 23 |

The three iPhone checkpoints match the editor's grids on the iPhone Duo simulator running iOS 27.2 at 3× scale, laid out as [the design](../../../../docs/design/README.md#rendering) describes. Portrait and landscape fill the window with the keyboard down. With the keyboard up in portrait, the grid fits the canvas above the keyboard and its key row. A recorded screen's capture with `--layout-only` measures each, as [testing](../../../../docs/testing.md#iphone) describes.

| Orientation | Window (pt) | Grid origin and size (pt) |
| --- | --- | --- |
| Portrait | 466 × 678 | (0, 0), 382 × 678 |
| Landscape | 678 × 466 | (0, 0), 594 × 466 |

For the complete session, apply the palette, PTY output and grid changes in recorded order. For a stand-alone renderer frame, start with a clean terminal at the checkpoint's grid and its recorded host palette. The two `Paint Swift buffer` output chunks come from a real Ctrl-L repaint at 80 × 24. For the iPhone grids, use the `Redraw after resize` output chunks between the corresponding resize and styled checkpoint. These are Vim's responses to the PTY's native size change. The generator separately plays each paint on a fresh target-sized grid and checks every visible row, cell, style, wrap flag and cursor position against the continuous session.

The runtime paints the `struct` keyword at row 1, column 3 with index 81 on dark and 5 on light. The gutter uses 11 on dark and 130 on light. Both status lines use Vim's native bold and reverse flags. The source, visual status-line format and cursor position are shared across appearances. The generator checks these colors and flags, the palette replies above, and that every grid in both recordings shows `Prompt.swift`'s numbered lines and the same status line.

## Reproduce

Run from the repository root with the [pinned reference](../README.md) installed. The first command records new PTY reads and timestamps. The second deterministically rebuilds expected screens from the checked-in captures. The generator checks the source and vimrc against their recorded hashes. [Capture setup](../shell-and-vim/README.md)

```sh
python3 Tests/Fixtures/reference/styled-vim/capture-styled.py
bun Tests/Fixtures/reference/generate.mjs
```
