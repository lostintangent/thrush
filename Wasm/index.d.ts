/**
 * A terminal without a display, for a server that keeps a program's screen while no client shows it.
 * Write the program's output to it, and it keeps the screen, history and modes as a terminal would.
 * Its replay redraws them on a client that attaches later.
 *
 * Every terminal lives in one instance of ThrushCore's WebAssembly module, which starts with the first.
 */
export declare class Terminal {
  #private;

  /** A blank terminal of `columns` by `rows`, each from 1 to 2,048. */
  constructor(columns: number, rows: number);

  /**
   * Writes a program's output to this terminal, and returns its reply, the bytes that answer any
   * queries in it, such as a cursor position request, or `undefined` when it asks nothing. A client
   * that receives the same output answers it too, so send each reply to the program, in order, only
   * for output no client receives. Characters and escape sequences can span writes.
   */
  write(bytes: Uint8Array): Uint8Array | undefined;

  /** Resizes the grid, reflowing history at soft wraps. Give the program's PTY the same size. */
  resize(columns: number, rows: number): void;

  /** The bytes that redraw this terminal's screen, history and modes on a blank one of the same size. */
  replay(): Uint8Array;

  /**
   * The rows a view shows `rowsFromBottom` rows up from the bottom of the screen, as views of the
   * module's memory that stay valid until the next call into the module.
   */
  frame(rowsFromBottom?: number): Frame;

  /**
   * The bytes to send the program for text, a paste, a key or a pointer event under the modes its
   * output set, or `undefined` when they send nothing.
   */
  encode(input: Input): Uint8Array | undefined;

  /** Records whether the page shows this terminal with keyboard focus, and returns the report a program asked for. */
  setFocused(focused: boolean): Uint8Array | undefined;

  /**
   * Sets the theme a frame's colors and a program's color queries use, and returns the report a
   * program asked for when the theme turns dark or light.
   */
  setTheme(theme: Theme): Uint8Array | undefined;

  /** The URI of the link a frame's cell names by number. */
  link(number: number): string | undefined;

  /** The text a program copied since the last call, to put on the clipboard. */
  takeCopiedText(): string | undefined;

  /** Frees this terminal now, rather than when it's collected. Its other methods throw afterward. */
  dispose(): void;
}

/** Colors as 0xrrggbb. */
export interface Theme {
  foreground: number;
  background: number;
  /** The eight ANSI colors, then their bright variants. */
  ansi: number[];
  cursor?: number;
}

export type Modifiers = { shift?: boolean; alt?: boolean; control?: boolean };

export type Input =
  | { text: string }
  | { paste: string }
  | ({
      /** A named key, F1 to F12, or the character a key types, for chords such as Control-C. */
      key:
        | "up" | "down" | "right" | "left" | "home" | "end" | "pageUp" | "pageDown" | "delete" | "enter"
        | "escape" | "backspace" | "tab" | "insert" | string;
    } & Modifiers)
  | ({
      pointer: "press" | "release" | "move";
      button?: "left" | "middle" | "right" | "none" | "wheelUp" | "wheelDown";
      /** The cell, counting from zero at the top left of the screen. */
      row: number;
      column: number;
    } & Modifiers);

/**
 * The rows a view shows. Sources/ThrushCore/Frame.swift lays out the words: two in `rowWords` for
 * each row, its generation's low 32 bits and 1 when it's wrapped, and six in `cells` for each cell:
 * the glyph, the foreground, background and underline colors, the attributes and the link number.
 */
export interface Frame {
  columns: number;
  rows: number;
  cursor: {
    row: number;
    column: number;
    visible: boolean;
    shape: "block" | "underline" | "bar";
    /** The blink a program chose, or `undefined` for the page's choice. */
    blink: boolean | undefined;
  };
  alternate: boolean;
  mouseTracking: "off" | "press" | "drag" | "all";
  synchronizedOutput: boolean;
  /** The rows of history above the screen, and how many of them this frame scrolled. */
  history: number;
  rowsFromBottom: number;
  generation: number;
  /** Every word of the frame, to copy it whole. */
  words: Uint32Array;
  /** The 256 indexed colors, then the default foreground, background and cursor, as 0xrrggbb. */
  colors: Uint32Array;
  rowWords: Uint32Array;
  cells: Uint32Array;
  /** Three words for each cell whose text has combining marks: the cell's index, then its text's offset and length in `text`. */
  clusters: Uint32Array;
  text: Uint8Array;
  title: string;
}
