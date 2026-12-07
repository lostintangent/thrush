// The canonical terminal state both emulators report, and how it is stored.
//
// A checkpoint is { name, size, cursor, buffer, modes, title, replies, bells?, notifications?, active, normal?, links?,
// commandRunning? }. A screen is { history?, visible } and a line is { wrapped, mark?, cells } where each cell is
// [text, width, style]. Trailing blank cells are omitted. Replies are bytes in a latin1 string. Bells count the
// times the bell rang since the last checkpoint, and notifications are what programs posted since, each as
// [title, body]. Both are left out when there are none.
// A style's `link=n` names the nth entry of links, each an `id;uri` numbered by first appearance.
// A mark is `prompt`, `prompt succeeded` or `prompt failed` once the command run from it ends, or `output`, and
// commandRunning is present only while a command runs, as OSC 133 marks them.
// Tests/Fixtures/Checkpoint.swift decodes the same shape, and Tests/Fixtures/Difference.swift compares two of them.

/** A case's steps, ending with the checkpoint named `end` that every case reaches. */
export const withEnd = steps => steps.at(-1)?.checkpoint === 'end' ? steps : [...steps, { checkpoint: 'end' }];

/** Interns cells and lines so long histories and repeated rows stay small in Git. */
export class Pool {
  values = [];
  #ids = new Map();
  id(value) {
    const key = JSON.stringify(value);
    let id = this.#ids.get(key);
    if (id === undefined) {
      id = this.values.length;
      this.values.push(value);
      this.#ids.set(key, id);
    }
    return id;
  }
}

export function pack(checkpoint, pools) {
  const packScreen = screen => screen && Object.fromEntries(Object.entries(screen).map(([key, lines]) => [key,
    lines.map(line => pools.lines.id([line.wrapped ? 1 : 0, ...line.cells.map(cell => pools.cells.id(cell)),
      ...(line.mark ? [line.mark] : [])]))]));
  return { ...checkpoint, active: packScreen(checkpoint.active), ...(checkpoint.normal && { normal: packScreen(checkpoint.normal) }) };
}
