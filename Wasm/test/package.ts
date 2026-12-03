import { Terminal } from "thrush";

// Checks the installed package as Bun, Node and a Bun-compiled binary run it, and as TypeScript
// reads its declarations.

const text = (value: string) => new TextEncoder().encode(value);

function same(actual: Uint8Array | undefined, expected: Uint8Array | undefined, what: string) {
  if (actual === expected) return;
  if (actual && expected && actual.length === expected.length && actual.every((byte, index) => byte === expected[index])) return;
  throw new Error(`${what}: ${actual ? JSON.stringify(new TextDecoder().decode(actual)) : "undefined"}`);
}

function fails(action: () => unknown, kind: typeof Error, what: string) {
  try {
    action();
  } catch (error) {
    if (error instanceof Error && error.constructor === kind) return;
    throw error;
  }
  throw new Error(`${what} didn't throw a ${kind.name}`);
}

const terminal = new Terminal(80, 24);
same(terminal.write(text("\x1b[1;31mhello\r\nworld")), undefined, "Text gets no reply");
same(terminal.write(text("\x1b[6n")), text("\x1b[2;6R"), "A cursor position request");

// A replay redraws a terminal on a blank one of the same size, which then replays the same bytes.
const redraw = (source: Terminal, columns: number, rows: number) => {
  const client = new Terminal(columns, rows);
  same(client.write(source.replay()), undefined, "A replay gets no reply");
  same(client.replay(), source.replay(), `A replay at ${columns} by ${rows}`);
  return client;
};
redraw(terminal, 80, 24);
terminal.resize(3, 24);
redraw(terminal, 3, 24);

// A disposed terminal stays inert, even after another takes its place in the module.
terminal.dispose();
terminal.dispose();
const next = redraw(new Terminal(40, 10), 40, 10);
fails(() => terminal.write(text("x")), Error, "Writing to a disposed terminal");
fails(() => terminal.resize(80, 24), Error, "Resizing a disposed terminal");
fails(() => terminal.replay(), Error, "Replaying a disposed terminal");
redraw(next, 40, 10);

for (const [columns, rows] of [[0, 24], [80, 1.5], [2049, 24], [80, NaN]]) {
  fails(() => new Terminal(columns, rows), RangeError, `A ${columns} by ${rows} terminal`);
  fails(() => next.resize(columns, rows), RangeError, `Resizing to ${columns} by ${rows}`);
}
fails(() => next.write("text" as unknown as Uint8Array), TypeError, "Writing a string");

// A client reads the screen as a frame and encodes what a person types for the program.
const client = new Terminal(10, 3);
client.write(text("\x1b]2;Tïtle\x07\x1b[31m\x1b]8;;https://example.com\x1b\\A\x1b]8;;\x1b\\\x1b[0m界e\u0301\x1b]52;c;aGk=\x07"));
const frame = client.frame();
const check = (ok: boolean, what: string) => { if (!ok) throw new Error(what); };
check(frame.columns === 10 && frame.rows === 3 && frame.title === "Tïtle", "A frame's size and title");
check(frame.cursor.row === 0 && frame.cursor.column === 4 && frame.cursor.visible, "A frame's cursor");
check(frame.cells[0] === 0x41 && frame.cells[1] === (1 << 24 | 1) && frame.cells[6] === (0x754c | 1 << 21), "A frame's cells");
check(client.link(frame.cells[5]) === "https://example.com", "A cell's link");
check(new TextDecoder().decode(frame.text.subarray(frame.clusters[1], frame.clusters[1] + frame.clusters[2])) === "e\u0301",
  "A cell's cluster");
check(client.takeCopiedText() === "hi" && client.takeCopiedText() === undefined, "Copied text");
same(client.encode({ key: "up" }), text("\x1b[A"), "The up arrow");
same(client.encode({ key: "c", control: true }), text("\x03"), "Control-C");
client.write(text("\x1b[?1h\x1b[?2004h\x1b[?1000h\x1b[?1006h\x1b[?1004h\x1b[?2031h"));
same(client.encode({ key: "up" }), text("\x1bOA"), "The up arrow in application mode");
same(client.encode({ paste: "a\nb" }), text("\x1b[200~a\rb\x1b[201~"), "A bracketed paste");
same(client.encode({ pointer: "press", button: "left", row: 1, column: 2 }), text("\x1b[<0;3;2M"), "A click");
same(client.setFocused(true), text("\x1b[I"), "Focus");
const light = { foreground: 0x000000, background: 0xffffff, ansi: Array(16).fill(0x808080), cursor: 0x0000ff };
same(client.setTheme(light), text("\x1b[?997;2n"), "Turning light");
same(client.setTheme(light), undefined, "The same theme");
check(client.frame().colors[1] === 0x808080 && client.frame().colors[257] === 0xffffff, "A frame's theme");
console.log(`thrush works in ${navigator.userAgent}`);
