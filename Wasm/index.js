import module from "./module.js";

// Each terminal is a handle into ThrushCore's WebAssembly module, which index.d.ts documents. Bytes
// cross through the module's memory: a write copies them into its input buffer, and a reply or a
// replay comes back as a copy of its output buffer.

// Every terminal shares the module's 4 GiB of memory. At the largest size, a screen and history
// styled cell by cell hold about 150 MiB, and their replay briefly needs about 550 MiB more.
const largest = 2048;
let instance;
const terminals = new FinalizationRegistry((handle) => instance.thrush_dispose(handle));

export class Terminal {
  #handle;

  constructor(columns, rows) {
    checkSize(columns, rows);
    this.#handle = core().thrush_new(columns, rows);
    terminals.register(this, this.#handle, this);
  }

  write(bytes) {
    const handle = this.#live();
    if (!(bytes instanceof Uint8Array)) throw new TypeError("Write a terminal's output as a Uint8Array.");
    const thrush = core();
    // Making room can grow the memory, which replaces its buffer.
    const input = thrush.thrush_input(bytes.length);
    new Uint8Array(thrush.memory.buffer, input, bytes.length).set(bytes);
    const length = thrush.thrush_write(handle, bytes.length);
    return length === 0 ? undefined : output(thrush, length);
  }

  resize(columns, rows) {
    const handle = this.#live();
    checkSize(columns, rows);
    core().thrush_resize(handle, columns, rows);
  }

  replay() {
    const handle = this.#live();
    const thrush = core();
    return output(thrush, thrush.thrush_replay(handle));
  }

  frame(rowsFromBottom = 0) {
    const handle = this.#live();
    if (!Number.isInteger(rowsFromBottom) || rowsFromBottom < 0) {
      throw new RangeError(`Scroll a frame up by a whole number of rows, not ${rowsFromBottom}.`);
    }
    const thrush = core();
    // Writing the frame can grow the memory, which replaces its buffer.
    const pointer = thrush.thrush_frame(handle, rowsFromBottom);
    return frame(thrush.memory.buffer, pointer);
  }

  encode(input) {
    const handle = this.#live();
    const thrush = core();
    const modifiers = (input.shift ? 1 : 0) | (input.alt ? 2 : 0) | (input.control ? 4 : 0);
    let length;
    if (typeof input.text === "string" || typeof input.paste === "string") {
      const paste = typeof input.paste === "string";
      length = thrush.thrush_encode_text(handle, store(thrush, paste ? input.paste : input.text), paste ? 1 : 0);
    } else if (typeof input.key === "string") {
      const named = keys.indexOf(input.key);
      const functionKey = /^F([1-9]|1[0-2])$/.exec(input.key);
      if (named >= 0) length = thrush.thrush_encode_key(handle, named, 0, modifiers);
      else if (functionKey) length = thrush.thrush_encode_key(handle, keys.length, Number(functionKey[1]), modifiers);
      else length = thrush.thrush_encode_key(handle, keys.length + 1, store(thrush, input.key), modifiers);
    } else if (typeof input.pointer === "string") {
      const action = actions.indexOf(input.pointer);
      const button = buttons.indexOf(input.button ?? "none");
      if (action < 0 || button < 0) throw new TypeError(`No pointer event is ${input.pointer} with ${input.button}.`);
      length = thrush.thrush_encode_pointer(handle, action, button, input.row, input.column, modifiers);
    } else {
      throw new TypeError("Encode text, a paste, a key or a pointer event.");
    }
    return length === 0 ? undefined : output(thrush, length);
  }

  setFocused(focused) {
    const handle = this.#live();
    const thrush = core();
    const length = thrush.thrush_set_focused(handle, focused ? 1 : 0);
    return length === 0 ? undefined : output(thrush, length);
  }

  setTheme(theme) {
    const handle = this.#live();
    if (theme.ansi?.length !== 16) throw new TypeError("A theme has 16 ANSI colors.");
    const thrush = core();
    const colors = [theme.foreground, theme.background, ...theme.ansi, theme.cursor ?? 0xffffff];
    const input = thrush.thrush_input(colors.length * 4);
    const view = new DataView(thrush.memory.buffer, input, colors.length * 4);
    colors.forEach((color, index) => view.setUint32(index * 4, color, true));
    const length = thrush.thrush_set_theme(handle, isDark(theme.background) ? 1 : 0);
    return length === 0 ? undefined : output(thrush, length);
  }

  link(number) {
    const handle = this.#live();
    const thrush = core();
    const length = thrush.thrush_link(handle, number);
    return length < 0 ? undefined : decoder.decode(output(thrush, length));
  }

  takeCopiedText() {
    const handle = this.#live();
    const thrush = core();
    const length = thrush.thrush_take_copied(handle);
    return length < 0 ? undefined : decoder.decode(output(thrush, length));
  }

  dispose() {
    if (this.#handle < 0) return;
    terminals.unregister(this);
    core().thrush_dispose(this.#handle);
    this.#handle = -1;
  }

  #live() {
    if (this.#handle < 0) throw new Error("This terminal was disposed.");
    return this.#handle;
  }
}

function checkSize(columns, rows) {
  const fits = (count) => Number.isInteger(count) && count >= 1 && count <= largest;
  if (!fits(columns) || !fits(rows)) {
    throw new RangeError(`A terminal is 1 to ${largest} columns by 1 to ${largest} rows, not ${columns} by ${rows}.`);
  }
}

const keys = ["up", "down", "right", "left", "home", "end", "pageUp", "pageDown", "delete", "enter", "escape",
  "backspace", "tab", "insert"];
const actions = ["press", "release", "move"];
const buttons = ["left", "middle", "right", "none", "wheelUp", "wheelDown"];
const shapes = ["block", "underline", "bar"];
const tracking = ["off", "press", "drag", "all"];
const encoder = new TextEncoder();
const decoder = new TextDecoder();

/** Copies text into the input buffer as UTF-8, and returns its length. */
function store(thrush, text) {
  const bytes = encoder.encode(text);
  const input = thrush.thrush_input(bytes.length);
  new Uint8Array(thrush.memory.buffer, input, bytes.length).set(bytes);
  return bytes.length;
}

/** Views of the words a frame left in memory, in the order Sources/ThrushCore/Frame.swift lays them out. */
function frame(buffer, pointer) {
  const header = new Uint32Array(buffer, pointer, 21);
  const words = new Uint32Array(buffer, pointer, header[1]);
  const [, , columns, rows, cursorRow, cursorColumn, cursor, modes, history, rowsFromBottom, low, high,
    colors, rowWords, cells, clusters, text, clusterCount, textLength, titleStart, titleLength] = header;
  const bytes = new Uint8Array(buffer, pointer + text * 4, textLength);
  return {
    columns,
    rows,
    cursor: {
      row: cursorRow,
      column: cursorColumn,
      visible: (cursor & 1) !== 0,
      shape: shapes[(cursor >> 1) & 3],
      blink: [undefined, true, false][(cursor >> 3) & 3],
    },
    alternate: (modes & 1) !== 0,
    mouseTracking: tracking[(modes >> 1) & 3],
    synchronizedOutput: (modes & 8) !== 0,
    history,
    rowsFromBottom,
    generation: high * 2 ** 32 + low,
    words,
    colors: words.subarray(colors, colors + 259),
    rowWords: words.subarray(rowWords, rowWords + rows * 2),
    cells: words.subarray(cells, cells + rows * columns * 6),
    clusters: words.subarray(clusters, clusters + clusterCount * 3),
    text: bytes,
    get title() {
      return decoder.decode(bytes.subarray(titleStart, titleStart + titleLength));
    },
  };
}

/** Whether white text contrasts more than black on a color, by WCAG's relative luminance. */
function isDark(color) {
  const linear = (component) => {
    const value = component / 255;
    return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
  };
  const luminance = 0.2126 * linear((color >> 16) & 255) + 0.7152 * linear((color >> 8) & 255) + 0.0722 * linear(color & 255);
  return (1 + 0.05) / (luminance + 0.05) > (luminance + 0.05) / 0.05;
}

/** A copy of the bytes a call left in the output buffer. */
function output(thrush, length) {
  return new Uint8Array(thrush.memory.buffer, thrush.thrush_output(), length).slice();
}

/** Starts the module the first time a terminal needs it, synchronously from the bytes it carries. */
function core() {
  if (instance) return instance;
  const text = atob(module);
  const bytes = new Uint8Array(text.length);
  for (let index = 0; index < text.length; index++) bytes[index] = text.charCodeAt(index);
  const wasi = {
    // The one system call ThrushCore makes, to seed hashing.
    random_get(pointer, length) {
      crypto.getRandomValues(new Uint8Array(instance.memory.buffer, pointer, length));
      return 0;
    },
  };
  instance = new WebAssembly.Instance(new WebAssembly.Module(bytes), { wasi_snapshot_preview1: wasi }).exports;
  instance._initialize();
  return instance;
}
