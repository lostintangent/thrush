// Writes Sources/ThrushCore/Parser/ColumnWidth+Table.swift: the pinned reference's Unicode 11 widths, with two
// changes from Unicode 18. Each scalar in U+1F000 to U+1FFFF that Unicode 18 makes wide is wide, apart from the
// regional indicators, and each narrow scalar with an emoji presentation sequence is marked a narrow emoji. The
// regional indicators and skin tone modifiers are marked too, since each may join the character before it.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { writeFile } from 'node:fs/promises';
import { Unicode11Addon, reference } from './headless.mjs';

let provider;
new Unicode11Addon().activate({ unicode: { register(value) { provider = value; } } });
assert.equal(provider.version, reference.unicode);

const unicode18 = 'https://www.unicode.org/Public/18.0.0/ucd/';
async function fetchPinned(path, sha256) {
  const response = await fetch(unicode18 + path);
  assert.ok(response.ok, `${path}: ${response.status}`);
  const bytes = Buffer.from(await response.arrayBuffer());
  assert.equal(createHash('sha256').update(bytes).digest('hex'), sha256, path);
  return bytes.toString('utf8');
}

// Each data line holds fields separated by semicolons, the first naming scalars in hexadecimal.
function* entries(text) {
  for (const line of text.split('\n')) {
    const data = line.split('#')[0].trim();
    if (data) yield data.split(';').map((field) => field.trim());
  }
}

const wide = new Set();
for (const [range, eastAsianWidth] of entries(await fetchPinned(
  'EastAsianWidth.txt', 'a0cf29eacd00cfcaec4381c6b7c281685f18dbb4e7ff82b4076ccb342ca839aa'))) {
  if (eastAsianWidth !== 'W' && eastAsianWidth !== 'F') continue;
  const [first, last = first] = range.split('..').map((scalar) => parseInt(scalar, 16));
  for (let scalar = Math.max(first, 0x1f000); scalar <= Math.min(last, 0x1ffff); scalar++) {
    if (scalar < 0x1f1e6 || scalar > 0x1f1ff) wide.add(scalar);
  }
}
const presentable = new Set();
for (const [sequence] of entries(await fetchPinned(
  'emoji/emoji-variation-sequences.txt', 'ff1707564aa1f1b2fcf4ec92d609d4cb26940bc0d4dcf07f5328ad6879e84da3'))) {
  const [base, selector] = sequence.split(' ').map((scalar) => parseInt(scalar, 16));
  if (selector === 0xfe0f) presentable.add(base);
}

// 0, 1 and 2 are columns. 3 marks a scalar whose width depends on the one before or after it: a narrow emoji,
// one column until a variation selector 16 widens it, a regional indicator, one column until it pairs with
// another into a flag, or a skin tone modifier, two columns until it joins the emoji before it.
function width(scalar) {
  if (scalar - 0x1f1e6 >>> 0 < 26 || scalar - 0x1f3fb >>> 0 < 5) return 3;
  const columns = provider.wcwidth(scalar);
  if (wide.has(scalar) && columns === 1) return 2;
  if (presentable.has(scalar) && columns === 1) return 3;
  return columns;
}
for (const scalar of wide) assert.notEqual(provider.wcwidth(scalar), 0, scalar.toString(16));

// A 256-scalar page is identical across many Unicode blocks. Emit each distinct page once.
const pageIndices = [];
const pages = [];
const indicesByWidth = new Map();
for (let start = 0; start < 0x110000; start += 256) {
  const widths = Array.from({ length: 256 }, (_, offset) => width(start + offset));
  const key = widths.join('');
  if (!indicesByWidth.has(key)) {
    indicesByWidth.set(key, pages.length);
    pages.push(widths);
  }
  pageIndices.push(indicesByWidth.get(key));
}
assert.ok(pages.length <= 256);

function lines(values, perLine) {
  const result = [];
  for (let i = 0; i < values.length; i += perLine) {
    result.push('        ' + values.slice(i, i + perLine).join(', ') + ',');
  }
  return result.join('\n');
}
// Pack 32 two-bit widths per word. The lowest bits are the first scalar in that word.
const words = [];
for (const page of pages) {
  for (let i = 0; i < page.length; i += 32) {
    let word = 0n;
    for (let j = 0; j < 32; j++) word |= BigInt(page[i + j]) << BigInt(2 * j);
    words.push('0x' + word.toString(16).padStart(16, '0'));
  }
}

const source = [
  '// Cell widths observed from the pinned reference\'s Unicode 11 provider, with the emoji plane\'s wide scalars',
  '// and the narrow emoji from Unicode 18. Regenerate with bun Tests/Fixtures/reference/generate-widths.mjs.',
  'extension ColumnWidth {',
  '    static let pageIndices: [UInt8] = [', lines(pageIndices, 32), '    ]',
  '    static let widthWords: [UInt64] = [', lines(words, 4), '    ]',
  '}', ''
].join('\n');
await writeFile(new URL('../../../Sources/ThrushCore/Parser/ColumnWidth+Table.swift', import.meta.url), source);
console.log(`${pages.length} pages, ${wide.size} wide emoji-plane scalars, ${presentable.size} emoji presentation bases`);
