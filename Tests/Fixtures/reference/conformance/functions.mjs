// One case per xterm control function and the variants that change its result.
//
// Each case paints a small canvas, places the cursor, applies the subject, records a checkpoint,
// then prints a marker so the attributes, charset and position the subject left behind show up too.
import { graphemes } from '../headless.mjs';

export const ESC = '\x1b', CSI = '\x1b[', OSC = '\x1b]', DCS = '\x1bP', BEL = '\x07', ST = '\x1b\\';
const encoder = new TextEncoder();

/** Concatenates strings (as UTF-8) and arrays of raw bytes. */
export function bytes(...parts) {
  const chunks = parts.map(part => typeof part === 'string' ? encoder.encode(part) : Uint8Array.from(part));
  const result = new Uint8Array(chunks.reduce((total, chunk) => total + chunk.length, 0));
  let offset = 0;
  for (const chunk of chunks) { result.set(chunk, offset); offset += chunk.length; }
  return result;
}

export const size = [20, 8];
// Columns on row 3: w0 i1 d2 e3 _4 界5-6 界7-8 _9 c10 d11 _12 翼13-14 e15 f16.
const canvas = [
  'ABCDEFGHIJKLMNOPQRST',
  'abcdefghijklmnopqrst',
  'wide 界界 cd 翼ef',
  `${CSI}1;31mbold red${CSI}m plain ${CSI}44mblue${CSI}m`,
  'klmnopqrstuvwxyz0123',
  'UVWXYZ',
].join('\r\n');

/** Where a subject runs. Setups use only printing, SGR, CUP and DECSTBM so they mean the same in both emulators. */
export const positions = {
  'middle': `${CSI}2;6H`,
  'line start': `${CSI}2;1H`,
  'last column': `${CSI}2;20H`,
  'pending wrap': `${CSI}2;20Ht`,
  'wide left half': `${CSI}3;6H`,
  'wide right half': `${CSI}3;7H`,
  'top row': `${CSI}1;6H`,
  'bottom row': `${CSI}8;6H`,
  'inside a scroll region': `${CSI}3;6r${CSI}4;6H`,
  'at a region bottom': `${CSI}3;6r${CSI}6;6H`,
  'at a region top': `${CSI}3;6r${CSI}3;6H`,
  'below a scroll region': `${CSI}2;4r${CSI}7;6H`,
};

const cases = [];
function add(subject, variant, ...steps) { addSized(size, subject, variant, ...steps); }
function addSized(size, subject, variant, ...steps) {
  const flat = steps.flatMap(step => typeof step === 'string' || step instanceof Uint8Array ? [{ write: step }] : [step])
    .map(step => step.write !== undefined && typeof step.write === 'string' ? { write: bytes(step.write) } : step);
  cases.push({ name: variant ? `${subject} · ${variant}` : subject, subject, size, steps: flat });
}
/** Runs the cases `body` adds on the reference with its graphemes addon, which prints emoji sequences as one character. */
function withGraphemes(body) {
  const start = cases.length;
  body();
  for (const testCase of cases.slice(start)) testCase.unicode = graphemes;
}
/** The usual shape: canvas, setup, subject, checkpoint, marker. */
function probe(subject, variant, setup, sequence, marker = '*') {
  add(subject, variant, canvas + setup, sequence, { checkpoint: 'subject' }, marker);
}

// Functions that take a count or position. Every parameter form runs mid-line, then a count of 3
// runs from each position that changes the outcome.
const counted = {
  ICH: ['@', ['line start', 'last column', 'pending wrap', 'wide left half', 'wide right half']],
  DCH: ['P', ['line start', 'last column', 'pending wrap', 'wide left half', 'wide right half']],
  ECH: ['X', ['last column', 'pending wrap', 'wide left half', 'wide right half']],
  CUU: ['A', ['top row', 'pending wrap', 'inside a scroll region', 'at a region top', 'below a scroll region']],
  CUD: ['B', ['bottom row', 'pending wrap', 'inside a scroll region', 'at a region bottom', 'below a scroll region']],
  CUF: ['C', ['last column', 'pending wrap', 'wide left half']],
  CUB: ['D', ['line start', 'pending wrap', 'wide right half']],
  CNL: ['E', ['bottom row', 'pending wrap', 'at a region bottom']],
  CPL: ['F', ['top row', 'pending wrap', 'at a region top']],
  CHA: ['G', ['pending wrap', 'wide right half']],
  HPA: ['`', ['pending wrap', 'wide right half']],
  HPR: ['a', ['last column', 'pending wrap']],
  VPA: ['d', ['pending wrap', 'inside a scroll region']],
  VPR: ['e', ['bottom row', 'pending wrap', 'inside a scroll region']],
  IL: ['L', ['top row', 'bottom row', 'pending wrap', 'inside a scroll region', 'below a scroll region']],
  DL: ['M', ['top row', 'bottom row', 'pending wrap', 'inside a scroll region', 'below a scroll region']],
  SU: ['S', ['pending wrap', 'inside a scroll region', 'below a scroll region']],
  SD: ['T', ['pending wrap', 'inside a scroll region', 'below a scroll region']],
  CHT: ['I', ['last column', 'pending wrap', 'wide left half']],
  CBT: ['Z', ['line start', 'pending wrap', 'wide right half']],
  SL: [' @', ['pending wrap', 'inside a scroll region', 'below a scroll region']],
  SR: [' A', ['pending wrap', 'inside a scroll region', 'below a scroll region']],
  DECIC: ["'}", ['pending wrap', 'inside a scroll region', 'below a scroll region', 'wide left half', 'wide right half']],
  DECDC: ["'~", ['pending wrap', 'inside a scroll region', 'below a scroll region', 'wide left half', 'wide right half']],
};
for (const [subject, [final, places]] of Object.entries(counted)) {
  for (const parameter of ['', '0', '1', '3', '99']) {
    probe(subject, parameter === '' ? 'no parameter' : `parameter ${parameter}`, positions.middle, `${CSI}${parameter}${final}`);
  }
  for (const place of places) probe(subject, place, positions[place], `${CSI}3${final}`);
}
probe('REP', 'after a wide character', `${CSI}3;10H界`, `${CSI}3b`);
probe('REP', 'after a combining mark', `${CSI}5;1He\u0301`, `${CSI}2b`);
probe('REP', 'after a control', `${CSI}2;6H\r`, `${CSI}3b`);
// REP repeats only a character printed right before it, so any control or sequence in between cancels it. That's
// why it isn't in the counted matrix, whose setups mostly end in a cursor move.
probe('REP', 'after a character', `${CSI}2;6Hx`, `${CSI}3b`);
probe('REP', 'parameter 0 after a character', `${CSI}2;6Hx`, `${CSI}0b`);
probe('REP', 'pending wrap', positions['pending wrap'], `${CSI}3b`);
probe('REP', 'in a style', `${CSI}2;6H${CSI}1;32mx`, `${CSI}3b`);
probe('REP', 'past the right margin', `${CSI}2;18Hx`, `${CSI}4b`);
probe('REP', 'after a wide character at the right margin', `${CSI}2;19H界`, `${CSI}2b`);
probe('REP', 'scrolling the screen', `${CSI}8;6Hx`, `${CSI}40b`);
probe('REP', 'without wraparound', `${CSI}?7l${CSI}2;18Hx`, `${CSI}4b`);
probe('REP', 'in insert mode', `${CSI}4h${CSI}2;6Hx`, `${CSI}3b`);
probe('REP', 'after a line-drawing character', `${ESC}(0${CSI}2;6Hq`, `${CSI}3b`);
probe('REP', 'after DEL', `${CSI}2;6Hx\x7f`, `${CSI}3b`);
probe('REP', 'after SGR', `${CSI}2;6Hx${CSI}1m`, `${CSI}3b`);
probe('REP', 'twice', `${CSI}2;6Hx`, `${CSI}2b${CSI}2b`);
probe('REP', 'with a C0 inside', `${CSI}2;6Hx`, `${CSI}2\rb`);
probe('REP', 'split across writes', `${CSI}2;6Hx${CSI}`, `3b`);
probe('REP', 'after an ignored sequence', `${CSI}2;6Hx${CSI}1<2m`, `${CSI}3b`);
probe('REP', 'after ST', `${CSI}2;6Hx\u009c`, `${CSI}3b`);
probe('REP', 'after an APC', `${CSI}2;6Hx${ESC}_apc\u009c`, `${CSI}3b`);
probe('REP', 'after an unsupported OSC', `${CSI}2;6Hx${OSC}9999;x${BEL}`, `${CSI}3b`);
probe('REP', 'after an unsupported DCS', `${CSI}2;6Hx${DCS}zz\u009c`, `${CSI}3b`);
probe('REP', 'after a cancelled sequence', `${CSI}2;6Hx${CSI}1\x18`, `${CSI}3b`);
probe('REP', 'as an 8-bit CSI', `${CSI}2;6Hx`, '\u009b3b');
probe('ICH', 'with a background color', `${positions.middle}${CSI}42m`, `${CSI}3@`);
probe('DCH', 'with a background color', `${positions.middle}${CSI}42m`, `${CSI}3P`);
probe('ECH', 'with a background color', `${positions.middle}${CSI}42m`, `${CSI}3X`);
probe('IL', 'with a background color', `${positions.middle}${CSI}42m`, `${CSI}2L`);
probe('DL', 'with a background color', `${positions.middle}${CSI}42m`, `${CSI}2M`);
probe('SU', 'with a background color', `${positions.middle}${CSI}42m`, `${CSI}2S`);
probe('SD', 'with a background color', `${positions.middle}${CSI}42m`, `${CSI}2T`);
// A scroll brings text beside a blank last cell under the pending wrap.
probe('SU', 'pending wrap on the alternate screen', `${CSI}?1049h${CSI}3;1Habc${positions['pending wrap']}`, `${CSI}S`);
probe('SD', 'pending wrap on the alternate screen', `${CSI}?1049h${CSI}1;1Habc${positions['pending wrap']}`, `${CSI}T`);
probe('EL 2', 'pending wrap on the alternate screen', `${CSI}?1049h${CSI}3;1Habc${positions['pending wrap']}`, `${CSI}41m${CSI}2K${CSI}m`);
for (const [subject, final] of [['SL', ' @'], ['SR', ' A'], ['DECIC', "'}"], ['DECDC', "'~"]]) {
  probe(subject, 'with a background color', `${positions.middle}${CSI}42m`, `${CSI}2${final}`);
  probe(subject, 'across soft-wrapped rows', `${CSI}6;1H${'x'.repeat(45)}${CSI}7;3H`, `${CSI}2${final}`);
  probe(subject, 'on the alternate screen', `${CSI}?1049h${CSI}2;1Habcdef${CSI}2;3H`, `${CSI}2${final}`);
}
// The reference keeps the columns a narrowing hides on the alternate screen, and a pending wrap edits from the
// first of them.
for (const [subject, final] of [['DECIC', "'}"], ['DECDC', "'~"]]) {
  add(subject, 'at a pending wrap on a narrowed alternate screen', `${canvas}${CSI}?1049h${CSI}2;1Habcdefghijklmnopqrst`,
    { resize: [12, 8] }, `${CSI}2;12Hx${CSI}2${final}`, { resize: [20, 8] }, { checkpoint: 'subject' }, '*');
}

// Absolute positioning.
for (const [subject, final] of [['CUP', 'H'], ['HVP', 'f']]) {
  for (const parameters of ['', '0;0', '3;4', '3', ';4', '99;99', '8;20', '2;99']) {
    probe(subject, parameters === '' ? 'no parameter' : `parameters ${parameters}`, positions.middle, `${CSI}${parameters}${final}`);
  }
}
probe('CUP', 'from a pending wrap', positions['pending wrap'], `${CSI}2;20H`);

// Erasing. The background color variants show which erasures keep the current background.
const erasures = { ED: 'J', EL: 'K', DECSED: '?J', DECSEL: '?K' };
for (const [subject, final] of Object.entries(erasures)) {
  for (const mode of ['', '0', '1', '2', '3', '99']) {
    const name = `${subject} ${mode || '0'}`;
    probe(name, mode === '' ? 'no parameter' : '', positions.middle, `${CSI}${final[0] === '?' ? '?' : ''}${mode}${final.at(-1)}`);
    if (mode === '' || mode === '3' || mode === '99') continue;
    const sequence = `${CSI}${final[0] === '?' ? '?' : ''}${mode}${final.at(-1)}`;
    probe(name, 'with a background color', `${positions.middle}${CSI}1;4;42m`, sequence);
    probe(name, 'from a pending wrap', positions['pending wrap'], sequence);
    probe(name, 'on a wide right half', positions['wide right half'], sequence);
    probe(name, 'on a wide left half', positions['wide left half'], sequence);
  }
}
for (const subject of ['ED', 'DECSED']) {
  const q = subject === 'DECSED' ? '?' : '';
  for (const mode of ['2', '3']) {
    add(`${subject} ${mode}`, 'with history', `${canvas}\r\n1\r\n2\r\n3\r\n4\r\n5`, `${CSI}${q}${mode}J`, { checkpoint: 'subject' }, '*');
  }
}
// ED 3 removes the rows above the screen, where a saved cursor's row can have scrolled. Each case is a
// listed reference defect.
for (const [variant, setup] of [
  ['then DECRC', `${CSI}2;3H${ESC}7`],
  ['then DECRC from a row in history', `${CSI}1;3H${ESC}7${CSI}8;1H\n\n`],
]) {
  add('ED 3', variant, `${canvas}\r\n1\r\n2\r\n3\r\n4\r\n5${setup}`, `${CSI}3J`, { checkpoint: 'subject' }, `${ESC}8*`);
}
// Erasing through the cursor at the bottom right of a small screen, where the reference's ED 1 fails.
// Each case is a listed reference defect.
for (const [variant, setup] of [
  ['from a pending wrap on the bottom row', 'ABCDEFGHI'],
  ['at the bottom right corner', `ABCDEFGHI${CSI}3;3H`],
  ['at the right margin below history', `ABCDEFGHIJKLMNOPQRSTU${CSI}1;3H`],
]) {
  addSized([3, 3], 'ED 1', variant, setup, `${CSI}1J`, { checkpoint: 'subject' }, '*');
}
for (const [subject, sequence] of [['DECSED 2', `${CSI}?2J`], ['DECSEL 2', `${CSI}?2K`], ['ED 2', `${CSI}2J`], ['ECH', `${CSI}3X`]]) {
  probe(subject, 'over protected cells', `${CSI}2;3H${CSI}1"qPROT${CSI}0"q${positions.middle}`, sequence);
}
probe('DECSCA 1', '', positions.middle, `${CSI}1"q`, 'p');
probe('DECSCA 0', 'after 1', positions.middle, `${CSI}1"q${CSI}0"q`, 'p');

// Graphic rendition. The marker prints in whatever rendition the subject leaves.
const renditions = [
  '', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', '21', '22', '23', '24', '25', '27', '28', '29',
  '30', '31', '32', '33', '34', '35', '36', '37', '39', '40', '41', '42', '43', '44', '45', '46', '47', '49', '53', '55', '59',
  '90', '91', '92', '93', '94', '95', '96', '97', '100', '101', '102', '103', '104', '105', '106', '107', '10', '11', '12', '20',
  '26', '50', '51', '52', '54', '60', '65', '73', '74', '75', '99', '1;2', '1;22', '2;22', '3;23', '4;24', '5;25',
  '7;27', '8;28', '9;29', '53;55', '1;4;31;42', '31;0;4', ';1', '1;;4', '0;;',
  '4:', '4:0', '4:1', '4:2', '4:3', '4:4', '4:5', '4:6', '4:3;24', '4:3;4', '21;24',
  '38;5;1', '38;5;9', '38;5;196', '38;5;255', '38;5;256', '38;5', '38;2;1;2;3', '38;2;255;0;300', '38;2;1;2',
  '38;0;1;2;3;4;4', '38;3;1;2;3', '38;4;1;2;3;4', '38;9', '48;5;2', '48;2;10;20;30', '38;5;1;1', '38;2;1;2;3;4',
  '38;2;1;2;3;48;5;4', '38:5:1', '38:2::1:2:3', '38:2:0:1:2:3', '38:2:1:2:3', '48:5:200', '48:2::40:50:60', '38:5:1;1', '38:7:1;92',
  '58;5;3', '58;2;7;8;9', '58:5:3', '58:2::7:8:9', '4;58;5;3', '4;58;2;7;8;9;59', '4:3;58:2::7:8:9',
  '4;58;5;3;24;4', '58;5;3;4', '4;58;5;3;0;4', '4:3;58;2;1;2;3;24;4', '1:2',
];
for (const parameters of renditions) {
  probe(`SGR ${parameters || '(empty)'}`.replace(/^SGR (\d+)$/, 'SGR $1'), '', `${positions.middle}${CSI}31;44m`, `${CSI}${parameters}m`, '*x');
}
probe('SGR 7', 'with default colors', positions.middle, `${CSI}7m`, '*');
probe('SGR 1', 'with an indexed color', positions.middle, `${CSI}1;34m`, '*');
probe('SGR 38;5', 'bright index with bold', positions.middle, `${CSI}1;38;5;4m`, '*');
probe('SGR 4', 'carried into an erase', positions.middle, `${CSI}4;43m`, `${CSI}K*`);
probe('SGR 9', 'carried into wide text', positions.middle, `${CSI}9;53m`, '界');
// One cell repainted in far more colors than its row has columns, between plain cells and two colored ones.
probe('SGR 38;5', 'changed on one cell more often than the row has columns', `${CSI}2;19H${CSI}31mx${CSI}32my${positions.middle}`,
  Array.from({ length: 60 }, (_, index) => `${CSI}38;5;${index + 16}mx\b`).join(''));

// A function reads 32 parameters, and 32 subparameters across them, and ignores the rest.
probe('SGR', 'past the parameter limit', positions.middle, `${CSI}${'1;'.repeat(31)}4;3m`);
probe('SGR', 'past the subparameter limit', positions.middle, `${CSI}3${':1'.repeat(30)};38:5:9;4:3m`);
probe('DECRST 7', 'past the parameter limit', positions.middle, `${CSI}?${'1;'.repeat(32)}7l`);

// Modes. Each set and reset is followed by the action the mode changes.
const decModes = {
  1: '', 2: '', 3: '', 4: '', 5: '', 6: `${CSI}3;6r${CSI}1;1H`, 7: `${CSI}2;19Habc`, 8: '', 9: '', 12: '',
  25: '', 40: '', 41: '', 44: '', 45: `${CSI}3;1H\b\b`, 47: 'alt', 66: '', 67: '', 69: '', 80: '', 95: '',
  1000: '', 1001: '', 1002: '', 1003: '', 1004: '', 1005: '', 1006: '', 1007: '', 1010: '', 1011: '', 1015: '',
  1016: '', 1034: '', 1035: '', 1036: '', 1039: '', 1042: '', 1043: '', 1046: '', 1047: 'alt', 1048: '',
  1049: 'alt', 1050: '', 2004: '', 2026: '', 2027: '', 2031: '', 2048: '', 9001: '',
};
for (const [mode, action] of Object.entries(decModes)) {
  for (const [subject, letter] of [['DECSET', 'h'], ['DECRST', 'l']]) {
    const before = subject === 'DECRST' ? `${CSI}?${mode}h` : '';
    probe(`${subject} ${mode}`, '', positions.middle + before, `${CSI}?${mode}${letter}`, action === 'alt' ? 'alt*' : action + '*');
  }
}
for (const mode of [47, 1047, 1049]) {
  add(`DECSET ${mode}`, 'and back with a changed cursor and rendition', canvas + positions.middle,
    `${CSI}?${mode}h${CSI}1;32mALT${CSI}5;5H`, { checkpoint: 'alternate' }, `${CSI}?${mode}l`, { checkpoint: 'subject' }, '*');
  add(`DECSET ${mode}`, 'twice', canvas + positions.middle, `${CSI}?${mode}hALT${CSI}?${mode}h`, { checkpoint: 'subject' }, '*');
  add(`DECRST ${mode}`, 'without the alternate screen', canvas + positions.middle, `${CSI}?${mode}l`, { checkpoint: 'subject' }, '*');
}
probe('DECSET 1048', 'then restore after moving', positions.middle, `${CSI}?1048h${CSI}31m${CSI}7;3H${CSI}?1048l`);
probe('DECSET 6', 'then CUP past the region', `${CSI}3;6r`, `${CSI}?6h${CSI}9;9H`);
probe('DECSET 6', 'then DECSC and DECRC', `${CSI}3;6r`, `${CSI}?6h${CSI}2;2H${ESC}7${CSI}?6l${ESC}8`);
probe('DECSET 6', 'then DSR 6', `${CSI}3;6r`, `${CSI}?6h${CSI}2;2H${CSI}6n`);
// Origin mode counts rows from the top margin and keeps the cursor within the region.
probe('DECSET 6', 'then DECXCPR', `${CSI}3;6r`, `${CSI}?6h${CSI}2;2H${CSI}?6n`);
probe('DECSET 6', 'then VPA and HVP', `${CSI}3;6r`, `${CSI}?6h${CSI}2da${CSI}3;4fb${CSI}9dc`);
probe('DECSET 6', 'then VPR', `${CSI}3;6r`, `${CSI}?6h${CSI}2;3H${CSI}1e`);
probe('DECSET 6', 'then relative moves', `${CSI}3;6r`, `${CSI}?6h${CSI}3;4H${CSI}Aa${CSI}Cb${CSI}2Gc`);
probe('DECSET 6', 'then relative moves in a region at the top', `${CSI}1;5r`,
  `${CSI}?6h${CSI}4;4H${CSI}2Aa${CSI}9Bb${CSI}3Cc${CSI}Dd${CSI}2Ge${CSI}9ef${CSI}2Fg${CSI}9Eh${CSI}2;3H${CSI}6n`);
probe('DECSET 6', 'then a region', '', `${CSI}?6h${CSI}3;6r`);
probe('DECSET 6', 'then DECSTR', `${CSI}3;6r`, `${CSI}?6h${CSI}2;2H${CSI}!p${CSI}2;2H`);
probe('DECSET 6', 'then DECRC from below the region', `${CSI}3;6r${CSI}8;5H${ESC}7`, `${CSI}?6h${ESC}8`);
probe('DECSET 6', 'then DECRST 1048 from above the region', `${CSI}3;6r${CSI}1;5H${CSI}?1048h`, `${CSI}?6h${CSI}?1048l`);
// Each screen keeps its own region, and the cursor moves into the region of the screen it returns to.
for (const mode of [47, 1047, 1049]) {
  probe(`DECSET ${mode}`, 'and back in origin mode', `${CSI}4;7r${CSI}?6h`,
    `${CSI}?${mode}h${CSI}2;3H${CSI}?${mode}l`);
}
probe('DECSET 47', 'and back in origin mode, then CUF', `${CSI}1;3r${CSI}?6h`, `${CSI}?47h${CSI}6;3H${CSI}?47l${CSI}C`);
probe('DECSET 47', 'in origin mode with a region', `${CSI}4;7r${CSI}?6h`, `${CSI}?47h${CSI}2;5r${CSI}2;3H`);
probe('DECRST 7', 'then a wide character at the edge', positions.middle, `${CSI}?7l${CSI}2;20H界`);
probe('DECRST 7', 'then a combining mark after a dropped wide character', positions.middle, `${CSI}?7l${CSI}2;19Ha界\u0301`);
probe('DECRST 7', 'then a combining mark alone at the edge', positions.middle, `${CSI}?7l${CSI}2;20Hx${CSI}m\u0301`);
// Text past the margin lands on the last column, which can hold a wide character's second half.
probe('DECRST 7', 'then a narrow character over a wide right half at the edge', positions.middle, `${CSI}?7l${CSI}2;17Hab界c`);
probe('DECRST 7', 'then a wide character dropped after a wide character at the edge', positions.middle, `${CSI}?7l${CSI}2;19H界界`);
probe('DECRST 7', 'then a wide character dropped on a wide right half', positions.middle, `${CSI}?7l${CSI}2;19H界${CSI}2;20H界`);
probe('DECSET 45', 'then BS across a wrap', '', `${CSI}2;1H${CSI}?7h${CSI}?45h${CSI}1;20Hxy\b\b\b`);
probe('DECSET 45', 'then BS from a pending wrap', '', `${CSI}?45h${CSI}2;20Ht\b`);
probe('DECSET 45', 'then BS across a wrap without wraparound', '', `${CSI}?45h${CSI}2;20Hxy${CSI}?7l\b\b`);
probe('DECSET 45', 'then BS at the top margin', '', `${CSI}3;6r${CSI}?45h${CSI}2;20Hxy\b\b`);
probe('DECSET 45', 'then BS on an unwrapped row', '', `${CSI}?45h${CSI}3;1H\b`);
probe('DECSET 45', 'then BS after an early-wrapped wide character', '', `${CSI}?45h${CSI}2;20H界\b\b\b`);
probe('DECSET 45', 'then BS onto an erased last cell', '', `${CSI}?45h${CSI}2;20Hxy${CSI}2;20H${CSI}X${CSI}3;2H\b\b`);
probe('DECSET 45', 'then DECSTR', '', `${CSI}?45h${CSI}!p`);
// Focus reports answer DECSET 1004 at once, then follow the host's focus while the mode is set.
const [focusIn, focusOut] = [{ focus: true }, { focus: false }];
add('DECSET 1004', 'while focused', focusIn, canvas + positions.middle, `${CSI}?1004h`, { checkpoint: 'subject' }, '*');
add('DECSET 1004', 'twice and in one list', canvas + positions.middle, `${CSI}?1004h${CSI}?1004;1004h`, { checkpoint: 'subject' }, '*');
add('DECSET 1004', 'between other replies', canvas + positions.middle, `${CSI}6n${CSI}?1004h${CSI}5n`, { checkpoint: 'subject' }, '*');
add('DECSET 1004', 'then focus changes', canvas + positions.middle, `${CSI}?1004h`, focusIn, focusOut,
  { checkpoint: 'subject' }, focusIn, '*');
add('DECRST 1004', 'then focus changes', canvas + positions.middle, `${CSI}?1004h`, focusIn, `${CSI}?1004l`, focusOut,
  { checkpoint: 'subject' }, '*');
add('DECSET 1004', 'after a full reset while focused', focusIn, canvas + positions.middle, `${CSI}?1004h${ESC}c`, focusOut,
  focusIn, `${CSI}?1004h`, { checkpoint: 'subject' }, '*');
add('DECSTR', 'with focus reporting', canvas + positions.middle, `${CSI}?1004h${CSI}!p`, focusIn, { checkpoint: 'subject' }, '*');
for (const [mode, action] of Object.entries({ 2: '', 4: 'ab', 12: '', 20: '\nx', 34: '' })) {
  probe(`SM ${mode}`, '', positions.middle, `${CSI}${mode}h`, action + '*');
  probe(`RM ${mode}`, '', positions.middle + `${CSI}${mode}h`, `${CSI}${mode}l`, action + '*');
}
probe('SM 4', 'pushing a wide character off the edge', `${CSI}3;6H`, `${CSI}4h`, 'abcdefghijklm');
probe('SM 4', 'inserting a wide character', positions.middle, `${CSI}4h`, '界');
probe('SM 4', 'at a pending wrap', positions['pending wrap'], `${CSI}4h`, 'x');
probe('SM 20', 'with VT and FF', positions.middle, `${CSI}20h`, 'a\x0bb\x0cc');

// Reports. Every query a program can send, answered or not.
const reports = {
  'DA1': `${CSI}c`, 'DA1 0': `${CSI}0c`, 'DA1 1': `${CSI}1c`, 'DA2': `${CSI}>c`, 'DA2 0': `${CSI}>0c`, 'DA3': `${CSI}=c`,
  'DSR 5': `${CSI}5n`, 'DSR 6': `${CSI}6n`, 'DSR 99': `${CSI}99n`, 'DECDSR 6': `${CSI}?6n`, 'DECDSR 15': `${CSI}?15n`,
  'DECDSR 25': `${CSI}?25n`, 'DECDSR 26': `${CSI}?26n`, 'DECDSR 53': `${CSI}?53n`, 'DECDSR 996': `${CSI}?996n`,
  'XTVERSION': `${CSI}>q`, 'XTVERSION 0': `${CSI}>0q`, 'kitty keyboard query': `${CSI}?u`,
  'kitty keyboard push': `${CSI}>1u`, 'kitty keyboard pop': `${CSI}<u`, 'kitty keyboard set': `${CSI}=1u`,
  'XTMODKEYS set': `${CSI}>4;2m`, 'XTMODKEYS reset': `${CSI}>4m`, 'XTQMODKEYS': `${CSI}?4m`,
  'XTWINOPS 11': `${CSI}11t`, 'XTWINOPS 13': `${CSI}13t`, 'XTWINOPS 14': `${CSI}14t`, 'XTWINOPS 16': `${CSI}16t`,
  'XTWINOPS 18': `${CSI}18t`, 'XTWINOPS 19': `${CSI}19t`, 'XTWINOPS 21': `${CSI}21t`, 'XTWINOPS 22;0': `${CSI}22;0t`,
  'XTWINOPS 23;0': `${CSI}23;0t`, 'XTWINOPS 8': `${CSI}8;10;40t`,
  'OSC 4 ?': `${OSC}4;1;?${BEL}`, 'OSC 4 ? 200': `${OSC}4;200;?${ST}`, 'OSC 4 ? several': `${OSC}4;0;?;15;?${BEL}`,
  'OSC 10 ?': `${OSC}10;?${BEL}`, 'OSC 11 ?': `${OSC}11;?${ST}`, 'OSC 12 ?': `${OSC}12;?${BEL}`,
  'OSC 10 ? and 11 ?': `${OSC}10;?;?${BEL}`, 'OSC 13 ?': `${OSC}13;?${BEL}`,
  'DECRQSS m': `${DCS}$qm${ST}`, 'DECRQSS r': `${DCS}$qr${ST}`, 'DECRQSS SP q': `${DCS}$q q${ST}`,
  'DECRQSS " q': `${DCS}$q"q${ST}`, 'DECRQSS " p': `${DCS}$q"p${ST}`, 'DECRQSS unknown': `${DCS}$qz${ST}`,
  'XTGETTCAP': `${DCS}+q544e${ST}`, 'XTGETTCAP Ms': `${DCS}+q4d73${ST}`, 'XTGETTCAP several': `${DCS}+q544e;4D73${ST}`,
};
for (const [subject, sequence] of Object.entries(reports)) probe(subject, '', positions.middle, sequence);
probe('DSR 6', 'at a pending wrap', positions['pending wrap'], `${CSI}6n`);
probe('DECDSR 6', 'at a pending wrap', positions['pending wrap'], `${CSI}?6n`);
probe('XTWINOPS 22;2', 'after a title', `${positions.middle}${OSC}2;original${BEL}`, `${CSI}22;2t`);
probe('XTWINOPS 23;2', 'after a push and a new title',
  `${positions.middle}${OSC}2;original${BEL}${CSI}22;2t${OSC}0;replacement${BEL}`, `${CSI}23;2t`);
probe('kitty keyboard query', 'after pushes, a pop and each kind of set', positions.middle,
  `${CSI}>1u${CSI}>5u${CSI}?u${CSI}<u${CSI}?u${CSI}=4;2u${CSI}?u${CSI}=4;3u${CSI}?u${CSI}=4u${CSI}?u`);
probe('kitty keyboard query', 'on each screen', positions.middle,
  `${CSI}>1u${CSI}?1049h${CSI}?u${CSI}>5u${CSI}?u${CSI}?1049l${CSI}?u${CSI}?1049h${CSI}?u`);
probe('kitty keyboard query', 'after DECSTR', positions.middle, `${CSI}>1u${CSI}!p${CSI}?u`);
probe('DECRQSS m', 'after a rendition', `${positions.middle}${CSI}1;4;38;5;100;48;2;1;2;3m`, `${DCS}$qm${ST}`);
probe('DECRQSS r', 'with a region', `${CSI}2;5r`, `${DCS}$qr${ST}`);
probe('DECRQSS SP q', 'after DECSCUSR 6', positions.middle, `${CSI}6 q${DCS}$q q${ST}`);
probe('DECRQSS SP q', 'after DECSET 12', positions.middle, `${CSI}?12h${DCS}$q q${ST}`);
probe('DECRQSS r', 'on the alternate screen', `${CSI}2;5r${CSI}?1049h${CSI}3;9r`, `${DCS}$qr${ST}${CSI}?1049l${DCS}$qr${ST}`);
probe('DECRQSS " q', 'after DECSCA 1', positions.middle, `${CSI}1"q${DCS}$q"q${ST}`);
probe('DECRQSS m', 'with parameters and an 8-bit introducer', positions.middle, `${DCS}1;2$qm${ST}\x90$qm\x9c`);
probe('DECRQSS m', 'with a private marker', positions.middle, `${DCS}?$qm${ST}`);
probe('DECRQSS m', 'with a longer payload', positions.middle, `${DCS}$q0m${ST}${DCS}$qmm${ST}${DCS}$q${ST}`);
probe('DECRQSS m', 'cancelled', positions.middle, `${DCS}$qm\x18${DCS}$qr\x1a`);
probe('DECRQSS m', 'ended by another escape sequence', positions.middle, `${DCS}$qm${ESC}[C`);
probe('OSC 4 ?', 'after OSC 4 set', positions.middle, `${OSC}4;1;rgb:12/34/56${BEL}${OSC}4;1;?${BEL}`);
probe('OSC 11 ?', 'after OSC 11 set', positions.middle, `${OSC}11;#102030${BEL}${OSC}11;?${BEL}`);
probe('OSC 104', 'after OSC 4 set', positions.middle, `${OSC}4;1;#abcdef${BEL}${OSC}104;1${BEL}${OSC}4;1;?${BEL}`);
probe('OSC 104', 'without parameters', positions.middle, `${OSC}4;1;#abcdef${BEL}${OSC}104${BEL}${OSC}4;1;?${BEL}`);
probe('OSC 110', 'after OSC 10 set', positions.middle, `${OSC}10;#abcdef${BEL}${OSC}110${BEL}${OSC}10;?${BEL}`);
probe('OSC 111', 'after OSC 11 set', positions.middle, `${OSC}11;#abcdef${BEL}${OSC}111${BEL}${OSC}11;?${BEL}`);
probe('OSC 112', 'after OSC 12 set', positions.middle, `${OSC}12;#abcdef${BEL}${OSC}112${BEL}${OSC}12;?${BEL}`);
// Program colors, observed through queries: each rule for fields, specifications, resets and lifetime.
const queryColors = (...indices) => `${OSC}4;${indices.map(index => `${index};?`).join(';')}${BEL}${OSC}10;?;?;?${BEL}`;
const colorSpecifications = ['rgb:f/0/8', 'rgb:ff/00/80', 'rgb:fff/000/888', 'rgb:ffff/0000/8888', 'RGB:AB/cD/eF', 'rgb:7/80/abc',
  '#abc', '#aabbcc', '#aaabbbccc', '#aaaabbbbcccc', '#ABCDEF', '#123456789'];
const invalidSpecifications = ['rgb:1/22/333', '#1234', 'rgb:1/2', 'rgb:1/2/3/4', 'rgb:g/0/0', 'red', '#', 'rgb:', 'rgb:+1/2/3',
  '#+12', 'rgb:12345/0/0', ' #123', '#123 ', 'rgb:1/2/3 ', '#１２３'];
probe('OSC 4 set', 'specifications', positions.middle,
  `${OSC}4;${colorSpecifications.map((spec, i) => `${i + 1};${spec}`).join(';')}${BEL}` + queryColors(...colorSpecifications.map((_, i) => i + 1)));
probe('OSC 4 set', 'invalid specifications', positions.middle,
  `${OSC}4;${invalidSpecifications.map((spec, i) => `${i + 1};${spec}`).join(';')}${BEL}` + queryColors(...invalidSpecifications.map((_, i) => i + 1)));
probe('OSC 4 set', 'indices', positions.middle, `${OSC}4;256;#111;x;#222;01;#333;-2;#444;;#555;0255;#666;7${BEL}` + queryColors(1, 2, 5, 7, 255));
probe('OSC 4 set', 'then a query in one command', positions.middle, `${OSC}4;1;#555;1;?;1;#777${BEL}${OSC}4;1;?${BEL}`);
probe('OSC 4 set', 'cancelled', positions.middle, `${OSC}4;1;#555\x18${OSC}4;2;#555\x1a` + queryColors(1, 2));
probe('OSC 4 set', 'ended by another escape sequence', positions.middle, `${OSC}4;3;#555${ESC}[C` + queryColors(3));
probe('OSC 4 ?', 'index 256', positions.middle, `${OSC}4;256;?;1${BEL}`);
probe('OSC 4 ?', 'with index 256 between others', positions.middle, `${OSC}4;1;?;256;?;15;?${BEL}`);
probe('OSC 4 ?', 'with an index that isn\'t a number', positions.middle, `${OSC}4;no;?;1;?${BEL}`);
probe('OSC 10 ?', 'cancelled', positions.middle, `${OSC}10;?\x18${OSC}4;1;?\x1a`);
// The host's theme answers for the first 16 colors and the defaults, and the rest are fixed.
const everyIndex = Array.from({ length: 256 }, (_, index) => index);
const hostColors = {
  foreground: '#d9e6f1', background: '#122434',
  ansi: ['#091321', '#a64152', '#25835b', '#b2832c', '#4277aa', '#98619b', '#367d81', '#acb8c2',
    '#566d7a', '#db697a', '#61b985', '#d6ae52', '#739cdd', '#c68cc2', '#71b8c4', '#e6f1ff'],
};
probe('OSC 4 ?', 'every index', positions.middle, queryColors(...everyIndex));
probe('OSC 4 ?', 'every index, with the host\'s colors', positions.middle, queryColors(...everyIndex));
cases.at(-1).palette = hostColors;
probe('OSC 10 set', 'through the cursor', positions.middle, `${OSC}10;#111;#222;#333;#444${BEL}` + queryColors());
probe('OSC 10 set', 'skipping an invalid field', positions.middle, `${OSC}10;bad;#222;;#444${BEL}` + queryColors());
probe('OSC 11 set', 'through the cursor', positions.middle, `${OSC}11;#222;#333;#444${BEL}` + queryColors());
probe('OSC 12 set', 'then a query', positions.middle, `${OSC}12;rgb:12/34/56${ST}${OSC}12;?${ST}`);
probe('OSC 10 ?', 'between sets', positions.middle, `${OSC}10;?;#222;?${BEL}${OSC}10;#111;?;?${BEL}`);
probe('OSC 104', 'with a list', positions.middle, `${OSC}4;1;#111;2;#222;3;#333;4;#444${BEL}${OSC}104;1;x;003;300;-4${BEL}` + queryColors(1, 2, 3, 4));
probe('OSC 104', 'with empty fields', positions.middle, `${OSC}4;1;#111${BEL}${OSC}104;;${BEL}` + queryColors(1));
probe('OSC 104', 'keeps default colors', positions.middle, `${OSC}4;1;#111;200;#222${BEL}${OSC}10;#333;#444;#555${BEL}${OSC}104;${BEL}` + queryColors(1, 200));
probe('OSC 110', 'with a payload', positions.middle, `${OSC}10;#111;#222;#333${BEL}${OSC}110;1;2${BEL}` + queryColors());
probe('OSC 112', 'without its set', positions.middle, `${OSC}10;#111;#222;#333${BEL}${OSC}112${BEL}${OSC}111${BEL}` + queryColors());
probe('RIS', 'keeps program colors', `${positions.middle}${OSC}4;1;#111${BEL}${OSC}10;#222;#333;#444${BEL}`, `${ESC}c` + queryColors(1));
probe('DECSTR', 'keeps program colors', `${positions.middle}${OSC}4;1;#111${BEL}${OSC}10;#222;#333;#444${BEL}`, `${CSI}!p` + queryColors(1));
add('OSC 4 set', 'split across writes', canvas + positions.middle, `${OSC}4;1;rgb:1`, `2/34/5`, `6${ESC}`, `\\${OSC}4;1;?${BEL}`, { checkpoint: 'subject' }, '*');
for (const mode of [1, 3, 6, 7, 12, 25, 45, 47, 66, 69, 1000, 1002, 1003, 1004, 1006, 1007, 1047, 1048, 1049, 2004, 2026, 2027, 2031, 2048, 9999]) {
  probe(`DECRQM ?${mode}`, '', positions.middle, `${CSI}?${mode}$p`);
  probe(`DECRQM ?${mode}`, 'after DECSET', positions.middle + `${CSI}?${mode}h`, `${CSI}?${mode}$p`);
}
for (const mode of [2, 4, 12, 20, 99]) probe(`DECRQM ${mode}`, '', positions.middle, `${CSI}${mode}$p`);

// Cursor style, saving and resetting.
for (const shape of ['', '0', '1', '2', '3', '4', '5', '6', '7', '8']) {
  probe(`DECSCUSR ${shape || '0'}`, shape === '' ? 'no parameter' : '', positions.middle, `${CSI}${shape} q`);
}
probe('DECSCUSR 0', 'after DECSCUSR 6', positions.middle, `${CSI}6 q${CSI}0 q`);
probe('DECSCUSR 0', 'with DECSET 12', positions.middle, `${CSI}?12h${CSI}2 q${CSI}0 q`);
probe('DECSC', 'and DECRC after moving and styling', positions.middle, `${ESC}7${CSI}1;31m${CSI}7;3H${ESC}8`);
probe('DECRC', 'without DECSC', positions.middle, `${CSI}1;31m${ESC}8`);
probe('DECSC', 'at a pending wrap', positions['pending wrap'], `${ESC}7${CSI}1;1H${ESC}8`);
// A cursor saved at the pending wrap comes back to that column once it's on the screen.
for (const [variant, setup, restore] of [
  ['', '', ''],
  ['over an erased last cell', `${CSI}2K`, ''],
  ['on the alternate screen', `${CSI}?47h${positions['pending wrap']}`, `${CSI}?47h`],
]) {
  const leave = restore ? `${CSI}?47l` : '';
  add('DECSC', `at a pending wrap, then wider${variant && `, ${variant}`}`, canvas + positions['pending wrap'] + setup,
    `${ESC}7${CSI}1;1H${leave}`, { checkpoint: 'subject' }, { resize: [25, 8] }, { checkpoint: 'resize 1' }, `${restore}${ESC}8*`);
}
probe('DECSC', 'with a charset', positions.middle, `${ESC}(0${ESC}7${ESC}(B${ESC}8`, 'lqk');
probe('SCOSC', 'and SCORC', positions.middle, `${CSI}s${CSI}1;31m${CSI}7;3H${CSI}u`);
probe('SCOSC', 'with parameters', positions.middle, `${CSI}1;5s${CSI}7;3H${CSI}u`);
probe('DECSTR', '', `${positions.middle}${CSI}1;31m${CSI}?25l${CSI}4h${CSI}?6h${CSI}3;6r${CSI}?7l${ESC}(0${CSI}?1h${ESC}=`, `${CSI}!p`, 'q*');
probe('RIS', '', `${positions.middle}${CSI}1;31m${CSI}?25l${CSI}3;6r${OSC}2;title${BEL}${CSI}?1049h`, `${ESC}c`, '*');
probe('DECALN', '', positions.middle, `${ESC}#8`);
probe('DECALN', 'inside a scroll region', `${CSI}3;6r`, `${ESC}#8`);
probe('DECALN', 'in origin mode with a region', `${CSI}3;6r${CSI}?6h`, `${ESC}#8`);
probe('DECALN', 'then a request for the margins', `${CSI}3;6r`, `${ESC}#8${DCS}$qr${ST}`);
probe('DECALN', 'over soft wraps', `${CSI}2;20Hxy`, `${ESC}#8`);
probe('DECALN', 'in a style', `${positions.middle}${CSI}1;31;44m`, `${ESC}#8`);

// Scrolling regions.
for (const parameters of ['', '2;5', '5;2', '3;3', '0;0', '2', ';5', '1;99', '2;8']) {
  probe(`DECSTBM`, parameters === '' ? 'no parameter' : `parameters ${parameters}`, positions.middle, `${CSI}${parameters}r`, `${CSI}8;1H\n\n*`);
}
probe('DECSTBM', 'from a pending wrap', positions['pending wrap'], `${CSI}2;5r`);

// Escape sequences.
const escapes = {
  IND: `${ESC}D`, NEL: `${ESC}E`, RI: `${ESC}M`, HTS: `${ESC}H`, DECKPAM: `${ESC}=`, DECKPNM: `${ESC}>`,
  LS2: `${ESC}n`, LS3: `${ESC}o`, LS1R: `${ESC}~`, LS2R: `${ESC}}`, LS3R: `${ESC}|`, 'DOCS %G': `${ESC}%G`, 'DOCS %@': `${ESC}%@`,
  'ESC unknown': `${ESC}Q`, 'ESC 6 (DECBI)': `${ESC}6`, 'ESC 9 (DECFI)': `${ESC}9`, 'ESC F': `${ESC}F`, 'ESC l': `${ESC}l`,
  'ESC #3': `${ESC}#3`, 'ESC #6': `${ESC}#6`, 'ESC SP F': `${ESC} F`, 'ST alone': ST,
};
for (const [subject, sequence] of Object.entries(escapes)) {
  probe(subject, '', positions.middle, sequence);
  if (['IND', 'NEL', 'RI'].includes(subject)) {
    for (const place of ['top row', 'bottom row', 'pending wrap', 'at a region top', 'at a region bottom', 'below a scroll region']) {
      probe(subject, place, positions[place], sequence);
    }
    probe(subject, 'with a background color', `${positions['bottom row']}${CSI}43m`, sequence);
  }
}
for (const [designate, set] of [['(', 'G0'], [')', 'G1'], ['*', 'G2'], ['+', 'G3'], ['-', 'G1'], ['.', 'G2'], ['/', 'G3']]) {
  const invoke = { G0: '', G1: '\x0e', G2: `${ESC}n`, G3: `${ESC}o` }[set];
  for (const charset of ['0', 'B', '<', '%5', '"?']) {
    probe(`SCS ${set} ${charset}`, designate === '(' || designate === ')' ? '' : `with ${designate}`, positions.middle,
      `${ESC}${designate}${charset}${invoke}`, "jklmnqtuvwx`afg~{}|#@[\\]^_'");
  }
}
// Thrush declines the national sets. Each case designates one into every slot and prints the characters
// those sets replace from each, one row per slot.
for (const charset of ['A', '4', 'C', '5', 'R', 'Q', 'K', 'Y', 'E', '6', 'Z', 'H', '7', '=']) {
  const slots = [['(', ''], [')', '\x0e'], ['*', `${ESC}n`], ['+', `${ESC}o`], ['-', '\x0e'], ['.', `${ESC}n`], ['/', `${ESC}o`]];
  probe('SCS national', charset, '', slots.map(([designate, invoke], row) =>
    `${CSI}${row + 1};1H${ESC}${designate}${charset}${invoke}#@[\\]^_\`{|}~`).join(''));
}
probe('SO', 'without a G1 designation', positions.middle, '\x0e', 'lqk');
probe('SI', 'after SO', positions.middle, `${ESC})0\x0e\x0f`, 'lqk');
probe('SCS G0 0', 'with wide text and combining marks', positions.middle, `${ESC}(0`, 'q界e\u0301x');
probe('SCS G0 0', 'across a reset', positions.middle, `${ESC}(0${ESC}c`, 'lqk');
probe('SS2', '', positions.middle, `${ESC}*0${ESC}N`, 'qq');
probe('SS3', '', positions.middle, `${ESC}+0${ESC}O`, 'qq');

// C0 and C1 controls.
const controls = {
  NUL: [0x00], SOH: [0x01], ENQ: [0x05], BEL: [0x07], BS: [0x08], HT: [0x09], LF: [0x0a], VT: [0x0b], FF: [0x0c],
  CR: [0x0d], DLE: [0x10], DC1: [0x11], CAN: [0x18], SUB: [0x1a], FS: [0x1c], US: [0x1f], DEL: [0x7f],
};
for (const [subject, code] of Object.entries(controls)) {
  probe(subject, '', positions.middle, bytes(code));
  for (const place of ['line start', 'pending wrap', 'wide right half', 'bottom row', 'at a region bottom']) {
    if (['BS', 'HT', 'LF', 'VT', 'FF', 'CR'].includes(subject)) probe(subject, place, positions[place], bytes(code));
  }
}
probe('HT', 'from the last tab stop', `${CSI}2;17H`, '\t');
probe('HT', 'three times', positions['line start'], '\t\t\t');
probe('HT', 'over styled text', `${positions['line start']}${CSI}41m`, '\t');
probe('HT', 'after a resize', '', { resize: [30, 8] }, `${CSI}2;1H\t\t\t`);
probe('HT', 'between printed words', positions['line start'], 'name\tvalue');
probe('HTS', 'then HT', `${CSI}2;1H`, `${CSI}4G${ESC}H${CSI}1G\t`);
probe('HTS', 'by C1 control', `${CSI}2;1H`, `${CSI}4G\u0088${CSI}1G\t`);
// A stop at the pending wrap becomes a column, and the default interval continues from it.
for (const [subject, variant, sequence] of [['HTS', '', `${ESC}H`], ['TBC 0', ' after HTS', `${ESC}H${CSI}g`]]) {
  add(subject, `at a pending wrap${variant}, then wider`, canvas + positions['pending wrap'], sequence,
    { checkpoint: 'subject' }, { resize: [30, 8] }, { checkpoint: 'resize 1' }, `${CSI}2;1H\t\t\t\t*`);
}
for (const mode of ['', '0', '3', '5']) probe(`TBC ${mode || '0'}`, mode === '' ? 'no parameter' : '', `${CSI}2;9H`, `${CSI}${mode}g${CSI}1G\t`);
probe('TBC 3', 'then CHT', `${CSI}2;1H`, `${CSI}3g${CSI}I`);
probe('BS', 'twice over a wide character', `${CSI}3;9H`, '\b\b');
probe('CAN', 'inside a CSI', positions.middle, `${CSI}1\x18m`);
probe('SUB', 'inside a CSI', positions.middle, `${CSI}1\x1am`);
probe('CAN', 'inside an OSC title', `${positions.middle}${OSC}2;kept${BEL}`, `${OSC}0;cancelled\x18`, 'after');
probe('SUB', 'inside an OSC title', `${positions.middle}${OSC}2;kept${BEL}`, `${OSC}2;cancelled\x1a`, 'after');
probe('ESC', 'inside a CSI', positions.middle, `${CSI}1${ESC}[4m`);
probe('C0', 'inside a CSI', positions.middle, `${CSI}1\r;4m`);
probe('C0', 'inside an OSC', positions.middle, `${OSC}2;ti\rtle${BEL}`);
probe('CSI', 'with too many parameters', positions.middle, `${CSI}${Array(40).fill(1).join(';')};4m`);
probe('CSI', 'with a huge parameter', positions.middle, `${CSI}99999999999C`);
probe('CSI', 'with intermediate and parameter disorder', positions.middle, `${CSI}1$2m`);
probe('CSI', 'with a private marker after parameters', positions.middle, `${CSI}1?m`);
probe('CSI', 'unknown final', positions.middle, `${CSI}1y`);
probe('CSI', 'with a space intermediate and unknown final', positions.middle, `${CSI}1 z`);
// Requests real programs send that the reference doesn't answer: vim's modifyOtherKeys query and
// terminal check, the kitty keyboard protocol from Codex, and an agent state report.
probe('CSI %m', 'from vim', positions.middle, `${CSI}0%m`);
probe('DCS z', 'from vim', positions.middle, `${DCS}zz${ST}`);
probe('CSI >u', 'push keyboard flags', positions.middle, `${CSI}>7u`);
probe('CSI <u', 'pop keyboard flags', positions.middle, `${CSI}<1u${CSI}<u`);
probe('OSC 7501', 'agent state', positions.middle, `${OSC}7501;state=working:app=codex${BEL}`);
for (const [subject, code] of [['IND', 0x84], ['NEL', 0x85], ['HTS', 0x88], ['RI', 0x8d], ['CSI', 0x9b], ['OSC', 0x9d], ['ST', 0x9c]]) {
  probe(`C1 ${subject}`, 'as UTF-8', positions.middle, String.fromCodePoint(code) + (subject === 'CSI' ? '4m' : subject === 'OSC' ? '2;t\x07' : ''));
  probe(`C1 ${subject}`, 'as a raw byte', positions.middle, bytes([code]));
}

// Text: widths, combining marks, wrapping and malformed UTF-8.
const texts = {
  'wide at the last column': [`${CSI}2;20H`, '界'],
  'wide at the second last column': [`${CSI}2;19H`, '界'],
  'wide over a wide right half': [positions['wide right half'], '翼'],
  'narrow over a wide left half': [positions['wide left half'], 'x'],
  'narrow over a wide right half': [positions['wide right half'], 'x'],
  'combining mark': [positions.middle, 'e\u0301\u0302'],
  'combining mark at line start': [positions['line start'], '\u0301'],
  'combining mark after a wrap': [`${CSI}2;20H`, 'xy\u0301'],
  'combining mark on a wide character': [positions.middle, '界\u0301'],
  'combining mark after a cursor move': [positions.middle, `e${CSI}C\u0301`],
  'combining mark after an ignored sequence': [positions.middle, `e${CSI}1<2m\u0301`],
  'combining mark at a pending wrap': [`${CSI}2;20H`, 'e\u0301'],
  // After SGR a combining mark has nothing to join, so it takes a cell of its own.
  'combining mark alone at a pending wrap': [`${positions['pending wrap']}${CSI}m`, '\u0301x'],
  'emoji': [positions.middle, '😀x'],
  'emoji newer than Unicode 11': [positions.middle, '🫠🩷x'],
  'emoji with VS15': [positions.middle, '☺\ufe0ex'],
  // Outside an emoji sequence each of these scalars is a character of its own, or joins as a mark.
  'VS16 on a letter': [positions.middle, 'a\ufe0fx'],
  'skin tone modifier on a letter': [positions.middle, 'a🏽x'],
  'skin tone modifier alone': [`${positions.middle}${CSI}m`, '🏽x'],
  'emoji after a letter and a ZWJ': [positions.middle, 'a\u200d👩x'],
  'Hangul jamo': [positions.middle, '\u1100\u1161\u11a8x'],
  'zero width space': [positions.middle, 'a\u200bb'],
  'zero width joiner alone': [positions.middle, 'a\u200db'],
  'byte order mark': [positions.middle, 'a\ufeffb'],
  'soft hyphen': [positions.middle, 'a\u00adb'],
  'fullwidth forms': [positions.middle, 'ＡＢ'],
  'ambiguous width': [positions.middle, '±§¶'],
  'unassigned private use': [positions.middle, '\ue000x'],
  'Devanagari cluster': [positions.middle, 'क्षx'],
  'Thai with marks': [positions.middle, 'กิ่x'],
  'long line wrapping twice': [positions['line start'], 'x'.repeat(45)],
  'text filling the screen': [`${CSI}8;1H`, 'y'.repeat(41)],
  'wide text wrapping': [positions['line start'], '界'.repeat(12)],
};
for (const [variant, [setup, text]] of Object.entries(texts)) probe('print', variant, setup, text);
// Emoji sequences: each flag, skin tone, ZWJ sequence and emoji presentation is one character two columns wide.
const sequences = {
  'emoji with VS16': [positions.middle, '☺\ufe0fx'],
  'ZWJ family': [positions.middle, '👨\u200d👩\u200d👧x'],
  'regional indicators': [positions.middle, '🇺🇸x'],
  'skin tone modifier': [positions.middle, '👍🏽x'],
  'keycap': [positions.middle, '1\ufe0f\u20e3x'],
  'lone regional indicator': [positions.middle, '🇺x'],
  'three regional indicators': [positions.middle, '🇺🇸🇯x'],
  'skin tone modifier on a narrow emoji': [positions.middle, '✌🏽x'],
  'ZWJ sequence from a narrow emoji': [positions.middle, '❤\u200d🔥x'],
  'ZWJ sequence with VS16': [positions.middle, '🏳\ufe0f\u200d🌈x'],
  'regional indicators split by SGR': [positions.middle, `🇺${CSI}1m🇸x`],
  'regional indicators split by a cursor move': [positions.middle, `🇺${CSI}2;7H🇸x`],
  'regional indicators at the last column': [`${CSI}2;20H`, '🇺🇸x'],
  'VS16 at the last column': [`${CSI}2;20H`, '❤\ufe0fx'],
  'skin tone modifier at a pending wrap': [`${CSI}2;19H`, '👍🏽x'],
  'regional indicators at the last column without autowrap': [`${CSI}?7l${CSI}2;20H`, '🇺🇸x'],
  'VS16 at the last column without autowrap': [`${CSI}?7l${CSI}2;20H`, '❤\ufe0fx'],
  'regional indicators in insert mode': [`${positions.middle}${CSI}4h`, '🇺🇸x'],
  'skin tone modifier on a narrow emoji in insert mode': [`${positions.middle}${CSI}4h`, '✌🏽x'],
  'VS16 in insert mode': [`${positions.middle}${CSI}4h`, '❤\ufe0fx'],
  'regional indicators over a wide right half': [positions['wide right half'], '🇺🇸x'],
  'VS16 over a wide right half': [positions['wide right half'], '❤\ufe0fx'],
  'narrow over a flag\'s left half': [`${positions.middle}🇺🇸${positions.middle}`, 'x'],
  'narrow over a flag\'s right half': [`${positions.middle}🇺🇸${CSI}2;7H`, 'x'],
};
withGraphemes(() => {
  for (const [variant, [setup, text]] of Object.entries(sequences)) probe('print', variant, setup, text);
  for (const [variant, writes] of [
    ['regional indicators split across writes', ['🇺', '🇸x']],
    ['skin tone modifier split across writes', ['👍', '🏽x']],
    ['ZWJ sequence split across writes', ['👨\u200d', '👩\u200d', '👧x']],
    ['VS16 split across writes', ['❤', '\ufe0fx']],
  ]) add('print', variant, canvas + positions.middle, ...writes, { checkpoint: 'subject' }, '*');
  probe('REP', 'after a flag', `${CSI}5;1H🇺🇸`, `${CSI}2b`);
  probe('REP', 'after a ZWJ sequence', `${CSI}5;1H👨\u200d👩\u200d👧`, `${CSI}2b`);
});
const malformed = {
  'lone continuation byte': [0x80], 'truncated two-byte': [0xc3], 'truncated three-byte': [0xe7, 0x95],
  'truncated four-byte': [0xf0, 0x9f, 0x98], 'overlong slash': [0xc0, 0xaf], 'surrogate': [0xed, 0xa0, 0x80],
  'beyond U+10FFFF': [0xf4, 0x90, 0x80, 0x80], 'invalid lead byte': [0xff], 'truncated then escape': [0xe7, 0x1b, 0x5b, 0x31, 0x6d],
  'truncated then newline': [0xe7, 0x95, 0x0a],
};
for (const [variant, code] of Object.entries(malformed)) probe('UTF-8', variant, positions.middle, bytes('a', code, 'b'));
add('UTF-8', 'split across writes', canvas + positions.middle, bytes([0xe7, 0x95]), bytes([0x8c, 0x78]), { checkpoint: 'subject' }, '*');
add('UTF-8', 'split after a 0x80 continuation byte', canvas + positions.middle, bytes([0xe2, 0x80]), bytes([0xa6, 0x78]), { checkpoint: 'subject' }, '*');
add('UTF-8', 'truncated, then text in the next write', canvas + positions.middle, bytes([0xe2, 0x82]), 'Z', { checkpoint: 'subject' }, '*');
add('CSI', 'split across writes', canvas + positions.middle, `${CSI}3`, ';4', 'H', { checkpoint: 'subject' }, '*');
add('OSC 2', 'split across writes', canvas + positions.middle, `${OSC}2;ti`, `tle${ESC}`, '\\', { checkpoint: 'subject' }, '*');
add('OSC 777', 'long, with ST split across writes', canvas + positions.middle, `${OSC}777;`, 'x'.repeat(16_384), ESC, '\\',
  { checkpoint: 'subject' }, 'after');
add('SOS', 'split across writes', canvas + positions.middle, `${ESC}Xstr`, `ing${ESC}`, '\\', { checkpoint: 'subject' }, '*');

// Operating system commands and other strings.
const strings = {
  'OSC 0': `${OSC}0;window and icon${BEL}`, 'OSC 1': `${OSC}1;icon${BEL}`, 'OSC 2': `${OSC}2;window${BEL}`,
  'OSC 2 with ST': `${OSC}2;window${ST}`, 'OSC 2 empty': `${OSC}2;${BEL}`, 'OSC 2 UTF-8': `${OSC}2;界 ✓${BEL}`,
  'OSC 2 with semicolons': `${OSC}2;a;b;c${BEL}`, 'OSC 2 without a payload separator': `${OSC}2${BEL}`,
  'OSC 2 then OSC 1': `${OSC}2;window${BEL}${OSC}1;icon${BEL}`, 'OSC 2 long': `${OSC}2;${'t'.repeat(2000)}${BEL}`,
  'OSC 2 with C1 ST': `${OSC}2;window\u009c`, 'OSC 2 unterminated then text': `${OSC}2;window`,
  'OSC 4 set': `${OSC}4;1;rgb:ff/00/00${BEL}`, 'OSC 7': `${OSC}7;file://host/Users/me${BEL}`,
  'OSC 8': `${OSC}8;;https://example.com${BEL}link${OSC}8;;${BEL}`, 'OSC 8 with id': `${OSC}8;id=1;https://example.com${ST}link${OSC}8;;${ST}`,
  'OSC 9': `${OSC}9;notification${BEL}`, 'OSC 10 set': `${OSC}10;#123456${BEL}`, 'OSC 11 set': `${OSC}11;rgb:1/2/3${BEL}`,
  'OSC 12 set': `${OSC}12;red${BEL}`, 'OSC 52': `${OSC}52;c;aGVsbG8=${BEL}`, 'OSC 52 ?': `${OSC}52;c;?${BEL}`,
  'OSC 104': `${OSC}104${BEL}`, 'OSC 133': `${OSC}133;P${BEL}`, 'OSC 633': `${OSC}633;A${BEL}`, 'OSC 777': `${OSC}777;notify;a;b${BEL}`,
  'OSC 1337': `${OSC}1337;SetUserVar=a=Yg==${BEL}`, 'OSC invalid number': `${OSC}x;payload${BEL}`,
  'DCS tmux passthrough': `${DCS}tmux;${ESC}${ESC}[1m${ST}`, 'DCS sixel': `${DCS}q#0;2;0;0;0#0~~${ST}`,
  'APC': `${ESC}_Gf=24;AAAA${ST}`, 'PM': `${ESC}^private${ST}`, 'SOS': `${ESC}Xstring${ST}`,
};
for (const [subject, sequence] of Object.entries(strings)) {
  const [name, ...rest] = subject.split(' ');
  const family = name === 'OSC' && /^\d+$/.test(rest[0]) ? `OSC ${rest.shift()}` : name;
  probe(family, rest.join(' ') || '', positions.middle, sequence, 'after');
}
probe('OSC 0', 'by C1 controls', positions.middle, '\u009d0;window\u009c', 'after');
add('OSC 2', 'first, after a byte order mark', `\uFEFF${OSC}2;build 界e\u0301${BEL}`, { checkpoint: 'subject' }, '*');
// Text ends a character cut short, so the bytes after it can't finish one.
probe('OSC 2', 'with UTF-8 cut short by text', positions.middle, bytes(`${OSC}2;`, [0xe7], 'a', [0x95, 0x8c], `b${BEL}`), 'after');

// Bells and notifications, which reach the app rather than the screen. BEL rings wherever a control executes, and
// not where it ends or fills a string. OSC 9 posts its text unless a number starts it, and OSC 777 posts `notify`.
const reachingTheApp = {
  'BEL inside CSI': `${CSI}3${BEL};4H`, 'BEL inside an escape sequence': `${ESC}(${BEL}0lqk`,
  'BEL inside DCS parameters': `${DCS}1${BEL}q${ST}`, 'BEL inside a DCS payload': `${DCS}q#0${BEL}~${ST}`,
  'BEL inside APC': `${ESC}_a${BEL}b${ST}`, 'BEL before an APC name': `${ESC}_${BEL}a${ST}`,
  'BEL three times': `${BEL}${BEL}${BEL}`,
  'BEL then RIS': `${BEL}${ESC}c`, 'BEL ending an OSC 9': `${OSC}9;done${BEL}${BEL}`,
  'OSC 9 with ST': `${OSC}9;done${ST}`, 'OSC 9 UTF-8': `${OSC}9;界 ✓${BEL}`, 'OSC 9 with semicolons': `${OSC}9;a;b${BEL}`,
  'OSC 9 empty': `${OSC}9;${BEL}`, 'OSC 9 without a payload separator': `${OSC}9${BEL}`,
  'OSC 9 progress': `${OSC}9;4;1;50${BEL}`, 'OSC 9 working directory': `${OSC}9;9;C:\\${BEL}`,
  'OSC 9 number alone': `${OSC}9;42${BEL}`, 'OSC 9 text starting with a digit': `${OSC}9;3 tests failed${BEL}`,
  'OSC 9 cancelled by CAN': `${OSC}9;ab\x18cd${BEL}`, 'OSC 9 then RIS': `${OSC}9;done${BEL}${ESC}c`,
  'OSC 9 twice': `${OSC}9;one${BEL}${OSC}9;two${ST}`,
  'OSC 777 with ST': `${OSC}777;notify;a;b${ST}`, 'OSC 777 UTF-8': `${OSC}777;notify;構築;界 ✓${BEL}`,
  'OSC 777 title only': `${OSC}777;notify;title${BEL}`, 'OSC 777 body only': `${OSC}777;notify;;body${BEL}`,
  'OSC 777 empty': `${OSC}777;notify;;${BEL}`, 'OSC 777 notify alone': `${OSC}777;notify${BEL}`,
  'OSC 777 body with semicolons': `${OSC}777;notify;t;a;b;c${BEL}`, 'OSC 777 another command': `${OSC}777;preexec${BEL}`,
};
for (const [subject, sequence] of Object.entries(reachingTheApp)) {
  const [name, ...rest] = subject.split(' ');
  probe(name === 'OSC' ? `OSC ${rest.shift()}` : name, rest.join(' '), positions.middle, sequence, 'after');
}
add('BEL', 'in two writes', canvas + positions.middle, BEL, BEL, { checkpoint: 'subject' }, '*');
add('OSC 9', 'split across writes', canvas + positions.middle, `${OSC}9;do`, `ne${ESC}`, '\\', { checkpoint: 'subject' }, '*');
add('OSC 777', 'split across writes', canvas + positions.middle, `${OSC}777;noti`, 'fy;a;', `b${BEL}`, { checkpoint: 'subject' }, '*');

// Links. Each one opens on a target, and the marker shows whether the pen still carries it.
const link = (target = 'https://a.example', parameters = '') => `${OSC}8;${parameters};${target}${BEL}`;
const unlink = `${OSC}8;;${BEL}`;
const links = {
  'without a parameter separator': `${OSC}8;https://a.example${BEL}ab`,
  'with parameters and no target': `${link(undefined, 'id=a')}ab${OSC}8;id=a;${BEL}cd`,
  'with a repeated id': `${link(undefined, 'id=a')}ab${unlink} ${link(undefined, 'id=a')}cd`,
  'with a repeated target and no id': `${link()}ab${unlink} ${link()}cd`,
  'with the same id and another target': `${link(undefined, 'id=a')}ab${link('https://b.example', 'id=a')}cd`,
  'with an empty id': `${link(undefined, 'id=')}ab${unlink} ${link(undefined, 'id=')}cd`,
  'with other parameters': `${link(undefined, 'x=1:id=b:y')}ab`,
  'with spaced parameters': `${link(undefined, ' id=a ')}ab${unlink}${link(undefined, 'id=a')}cd`,
  'with a long target': `${link(`https://a.example/${'a'.repeat(2065)}`)}ab`,
  'reopened without closing': `${link()}ab${link('https://b.example')}cd`,
  'with UTF-8 in the target': `${link('https://a.example/日本')}ab`,
  'across a wrap': `${CSI}2;18H${link()}wrapped`,
  'with wide text': `${link()}界界`,
  'then SGR 0': `${link()}${CSI}1;4mab${CSI}0m`,
  'then EL': `${link()}ab${CSI}K`,
  'then ICH and IL': `${link()}ab${CSI}2@${CSI}L`,
  'then ECH': `${link()}${CSI}3X`,
  'then scrolled into history': `${link()}ab${'\n'.repeat(9)}`,
  'then DECSC and DECRC': `${link()}${ESC}7${unlink}${ESC}8`,
  'then DECRC': `${ESC}7${link()}${ESC}8`,
  'then ED 2': `${link()}ab${CSI}2J`,
  'then DL': `${link()}ab${CSI}M`,
  'then DECSTR': `${link()}${CSI}!p`,
  'then RIS': `${link()}${ESC}c`,
  'into the alternate screen': `${link()}${CSI}?1049h`,
  'out of the alternate screen': `${CSI}?1049h${link()}ab${CSI}?1049l`,
};
for (const [variant, sequence] of Object.entries(links)) probe('OSC 8', variant, positions.middle, sequence, '*x');
// A replay saves the cursor with the open link, so a client resumed before the link closes saves one too.
probe('OSC 8', 'then DECSC, then closed and DECRC', positions.middle, `${ESC}7${link()}ab`, `${unlink}${ESC}8*`);
// A link closed before a DECRC that restores a character set stays closed.
probe('DECRC', 'with a character set, after a link', positions.middle, `${ESC}(0${ESC}7${ESC}(B${CSI}8;1H${link()}ab${unlink}${ESC}8`);
probe('DECRC', 'after an underline style and color', positions.middle, `${CSI}4m${ESC}7${CSI}4:3;58;5;3m${ESC}8`, '*x');
probe('DECALN', 'with an underline', positions.middle, `${CSI}4:3;58;5;3;53m${ESC}#8`);

// Resizing. Each resize records a checkpoint so reflow is compared step by step, and a string
// between sizes is written there.
const resizes = {
  'narrower with a soft wrap': [`${CSI}2;1H${'x'.repeat(30)}`, [[12, 8], [20, 8], [7, 8]]],
  'narrower with wide text': [`${CSI}2;1H${'界'.repeat(14)}`, [[11, 8], [20, 8], [5, 8]]],
  'shorter with the cursor at the bottom': [`${CSI}8;3H`, [[20, 4], [20, 8], [20, 2]]],
  'shorter with the cursor at the top': [`${CSI}1;3H`, [[20, 4], [20, 8]]],
  'taller with history': [`\r\n1\r\n2\r\n3\r\n4\r\n5\r\n6`, [[20, 12], [20, 4], [20, 10]]],
  'wider and narrower at a pending wrap': [positions['pending wrap'], [[25, 8], [20, 8], [10, 8]]],
  'narrower after cutting a wide glyph': [`${CSI}7;1H${'x'.repeat(18)}${CSI}41m界${CSI}m`, [[19, 8], '\r\n', [10, 8]]],
  'narrower after cutting a wide glyph from a wrapped row': [`${CSI}7;1H${'x'.repeat(18)}界y\r${CSI}X`, [[19, 8], '\r\n', [10, 8]]],
  'narrower with combining marks': [`${CSI}6;1H${'x'.repeat(20)}abn\u0303de\u0301${CSI}8;1H`, [[18, 8]]],
  'on the alternate screen': [`${CSI}?1049h${CSI}2;1Halternate text that wraps around`, [[10, 4], [20, 8], [30, 10]]],
  'on the alternate screen, then back': [`${CSI}?1049h${CSI}2;1Halternate text`, [[6, 8], [20, 8], `${CSI}?1049l`]],
  'with a scroll region': [`${CSI}3;6r${CSI}4;1H`, [[20, 5], [20, 9]]],
  // A screen asked for one column has two.
  'to one column': [positions['bottom row'], [[1, 8], [20, 8]]],
};
for (const [variant, [setup, steps]] of Object.entries(resizes)) {
  let count = 0;
  add('resize', variant, canvas + setup, ...steps.flatMap(step =>
    typeof step === 'string' ? [step] : [{ resize: step }, { checkpoint: `resize ${++count}` }]), '*');
}
// Narrowing with the cursor above rows that make room for the added ones.
addSized([5, 3], 'resize', 'narrower above text', `\r\nabc\r\n12345${CSI}H`, { resize: [2, 3] }, { checkpoint: 'resize 1' }, '*');
// Narrowing keeps the cursor on its line when a line below it wraps, with no history, and with history and a
// wrapped line above it too. At the history limit, the saved cursor stays on its line.
addSized([10, 5], 'resize', 'narrower above a wrapped line', `x\r\nabcdefghijklmnopqrst${CSI}1;2H`,
  { resize: [5, 5] }, { checkpoint: 'resize 1' }, '*');
addSized([10, 5], 'resize', 'narrower between wrapped lines, with history',
  `1\r\n2\r\nabcdefghijklmnopqrst\r\nx\r\nabcdefghijklmnopqrst${CSI}3;2H`, { resize: [5, 5] }, { checkpoint: 'resize 1' }, '*');
addSized([10, 4], 'resize', 'narrower at the history limit, then DECRC',
  `${'h\r\n'.repeat(1000)}abcdefghijklmnopqrst\r\nsaved\r\nlast${CSI}3;1H${ESC}7${CSI}4;5H`,
  { resize: [5, 4] }, { checkpoint: 'resize 1' }, `${ESC}8*`);
// Widening drops the rows of a line that its erased cells leave empty.
addSized([10, 5], 'resize', 'wider over erased rows of a wrapped line',
  `${'a'.repeat(25)}${CSI}2;1H${CSI}10X${CSI}3;1H${CSI}10X${CSI}4;1Hb`, { resize: [15, 5] }, { checkpoint: 'resize 1' }, '*');
addSized([1, 2], 'resize', 'from one column', 'ABC', { checkpoint: 'subject' }, { resize: [6, 3] }, { checkpoint: 'resize 1' }, '*');
// Narrowing that leaves the cursor on a wide character's right half, before a combining mark for it.
// Without the canvas no line below the cursor reflows, so the cursor stays on its own line.
add('resize', 'narrower onto a wide right half, then a combining mark', `${CSI}2;15H界`,
  { resize: [16, 8] }, { checkpoint: 'resize 1' }, '\u0301', { checkpoint: 'subject' }, '*');
add('resize', 'narrower onto a wide right half, then REP', `${CSI}2;15H界`,
  { resize: [16, 8] }, { checkpoint: 'resize 1' }, `${CSI}b`, { checkpoint: 'subject' }, '*');
// The run of text goes on through a narrowing only where a character in the pen ends at the cursor.
for (const [place, setup, columns] of [
  ['within a run', `${CSI}44m${'x'.repeat(14)}`, 7],
  ['after text in another style', `${CSI}44mabcdefgh${CSI}mxy`, 5],
]) {
  for (const [variant, subject] of [['REP', `${CSI}b`], ['a combining mark', '\u0301']]) {
    addSized([10, 3], 'resize', `narrower ${place}, then ${variant}`, setup,
      { resize: [columns, 3] }, { checkpoint: 'resize 1' }, subject, { checkpoint: 'subject' }, '*');
  }
}

// The two recorded clear programs erase history on opposite sides of CUP and ED 2.
// Split each CSI inside its header and observe each completed function before the prompt.
for (const [name, functions] of [['system', ['3J', 'H', '2J']], ['Homebrew', ['H', '2J', '3J']]]) {
  addSized([6, 3], 'ED 2', `${name} clear across reads`, 'old\r\n1234567\r\nmore\r\nlast',
    { checkpoint: 'populated history' },
    ...functions.flatMap(final => [ESC, '[', final, { checkpoint: `CSI ${final}` }]), 'new$ ');
}

// Command marks. A shell marks where each prompt starts with A, where its command's output starts with C, and the
// command's end with D and its exit status. Each mark belongs to its row, so the cases after the marks' own
// move, erase and reflow the rows they're on.
const mark = code => `${OSC}133;${code}${BEL}`;
const prompt = `${mark('A')}$ `;
/** A command typed at a prompt and its output, as zsh and bash integrations mark them. */
const command = (line, output, status) => `${prompt}${line}\r\n${mark('C')}${output}${mark(`D;${status}`)}`;
// Rows 0 to 4 are `$ ls` (prompt 0), `a` (output), `b`, `$ false` (prompt 1) and `$ `, which started as false's
// output row before the next prompt took it.
const session = command('ls', 'a\r\nb\r\n', 0) + command('false', '', 1) + prompt;
for (const [subject, variant, ...steps] of [
  ['OSC 133 A', 'at a line start', prompt],
  ['OSC 133 A', 'after output without a newline', `out${prompt}`],
  ['OSC 133 A', 'at a pending wrap', `${'x'.repeat(12)}${prompt}`],
  ['OSC 133 A', 'with options', `${mark('A;aid=7;cl=m')}$ `],
  ['OSC 133 A', 'while a command runs', `${prompt}sleep\r\n${mark('C')}zz\r\n${prompt}`, { checkpoint: 'subject' }, mark('D;1')],
  ['OSC 133 A', 'with a parameter', `${OSC}133A${BEL}${OSC}133${BEL}$ `],
  ['OSC 133 N and P', 'after output without a newline', `out${mark('N')}${mark('P;k=i')}$ `],
  ['OSC 133 B', '', `${prompt}${mark('B')}ls`],
  ['OSC 133 C', 'on the row after the prompt', `${prompt}ls\r\n${mark('C')}a`],
  ['OSC 133 C', "on the prompt's row", `${prompt}${mark('C')}ls`],
  ['OSC 133 C', 'with options', `${prompt}ls\r\n${mark('C;cmdline_url=ls')}a\r\n${prompt}ls\r\n${mark('C;')}b`],
  ['OSC 133 C', 'without a prompt', `${mark('C')}a`],
  ['OSC 133 D', 'with a status', command('false', '', 1)],
  ['OSC 133 D', 'with options', command('false', '', '2;aid=7')],
  ['OSC 133 D', 'without a status', `${prompt}ls\r\n${mark('C')}a\r\n${mark('D')}`],
  ['OSC 133 D', 'with an empty status', command('ls', 'a\r\n', '')],
  ['OSC 133 D', 'with a status over 255', command('a', '', 300) + command('b', '', '9'.repeat(30))],
  ["OSC 133 D", "with a status that isn't a number", command('a', '', -1) + command('b', '', 'x')],
  ['OSC 133 D', 'after ⌃C', command('sleep 9', '^C\r\n', 130)],
  ['OSC 133 D', 'without a command', `${prompt}${mark('D;1')}`],
  ['OSC 133 D', 'twice', `${command('false', '', 1)}${mark('D;2')}`],
  ['OSC 133 D', 'on the next command after none ended', `${prompt}a\r\n${prompt}b\r\n${mark('C')}${mark('D;3')}`],
  ['OSC 133 D', 'after its prompt scrolled into history', command('seq 5', '1\r\n2\r\n3\r\n4\r\n5\r\n', 0)],
  ['OSC 133 D', 'after its prompt was erased', `${prompt}\r\n1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n${prompt}clear\r\n${mark('C')}${CSI}H${CSI}2J${mark('D;0')}`],
  ['OSC 133 D', 'after DL deleted its prompt', `${command('true', '', 0)}${prompt}top\r\n${mark('C')}1\r\n${CSI}2;1H${CSI}M${CSI}3;1H`,
    { checkpoint: 'subject' }, mark('D;1')],
  ['OSC 133 D', 'after its prompt left a full history', `${prompt}seq\r\n${mark('C')}${Array.from({ length: 1010 }, (_, n) => n).join('\r\n')}\r\n${mark('D;0')}${prompt}`],
  ['ED 3', 'in a running command whose prompt left a full history',
    `${prompt}seq\r\n${mark('C')}${Array.from({ length: 1010 }, (_, n) => n).join('\r\n')}\r\n${CSI}3J${CSI}H${CSI}2Jok\r\n`,
    { checkpoint: 'subject' }, mark('D;0')],
  ['ED 0', 'over command marks', session, `${CSI}2;2H${CSI}J`],
  ['ED 1', 'over command marks', session, `${CSI}4;3H${CSI}1J`],
  ['ED 2', 'over command marks', session, `${CSI}2J`],
  ['DECSED 2', 'over command marks', session, `${CSI}?2J`],
  ['ED 3', 'over command marks', `1\r\n2\r\n3\r\n${session}`, { checkpoint: 'marked' }, `${CSI}3J`],
  ['ED 0', 'from the first column of the prompt the shell waits at', session, `${CSI}5;1H${CSI}J$ `],
  ['ED 1', 'at a pending wrap in a running command',
    `${command('true', '', 0)}${prompt}${mark('C')}${'x'.repeat(10)}${CSI}1J`, { checkpoint: 'subject' }, mark('D;1')],
  ['EL 2', 'over command marks', session, `${CSI}4;1H${CSI}2K`],
  ['IL', 'over command marks', session, `${CSI}2;1H${CSI}2L`],
  ['DL', 'over command marks', session, `${CSI}2;1H${CSI}2M`],
  ['SU', 'over command marks', session, `${CSI}2S`],
  ['SD', 'over command marks', session, `${CSI}2T`],
  ['LF', 'in a scroll region over command marks', session, `${CSI}2;5r${CSI}5;1H\n\n`],
  ['LF', 'in a scroll region at the top over command marks', session, `${CSI}1;4r${CSI}4;1H\n\n`],
  ['RIS', 'while a command runs', `${prompt}reset\r\n${mark('C')}${ESC}c`, { checkpoint: 'subject' }, mark('D;0'), prompt],
  ['DECSTR', 'over command marks', session, `${CSI}!p`],
  ['DECSET 1049', 'over command marks', session, `${CSI}?1049h${CSI}H${prompt}`, { checkpoint: 'alternate' }, `${CSI}?1049l`],
  ['resize', 'over command marks', command('echo abcdefghij', 'abcdefghij\r\n', 0) + prompt,
    { resize: [8, 6] }, { checkpoint: 'resize 1' }, { resize: [16, 6] }, { checkpoint: 'resize 2' },
    { resize: [16, 2] }, { checkpoint: 'resize 3' }, { resize: [12, 6] }, { checkpoint: 'resize 4' }],
]) addSized([12, 6], subject, variant, ...steps);
// A command whose prompt reflows to another row ends at the prompt its rows carried there, not the one that took its
// old row.
addSized([40, 8], 'OSC 133 D', 'after a resize reflowed its prompt',
  `${'x'.repeat(39)}\r\n${command('good', '', 0)}${prompt}running\r\n${mark('C')}`, { resize: [13, 8] },
  { checkpoint: 'subject' }, mark('D;1'));

// Erasing the screen at a two-line prompt, in the bytes zsh 5.9 and bash 5.3 send at 20 columns with hooks that end
// each command and start its prompt from precmd or PROMPT_COMMAND, and run its command from preexec or PS0. ⌃L draws
// the prompt again without its mark, so the prompt erased with the screen takes the cursor's row. A command that
// erases its prompt, as `clear` and jest's watch mode do, starts again on the first row erased, where its end then
// marks the prompt, and one that erases from the row its output starts on, as a progress display may, keeps its output
// starting there. Homebrew's `clear` homes the cursor before it erases the screen and then history, the system's
// erases history first, a vt100's erases from the top without history, and jest erases before it homes the cursor.
const zshPrompt = status => `${CSI}1m${CSI}7m%${CSI}27m${CSI}1m${CSI}0m${' '.repeat(19)}\r \r${mark(`D;${status}`)}`
  + `${mark('A')}\r${CSI}0m${CSI}27m${CSI}24m${CSI}J~/thrush\r\n% ${CSI}K${CSI}?2004h`;
const zshCommand = (line, output, status) => `${line}${CSI}?2004l\r\r\n${mark('C')}${output}${zshPrompt(status)}`;
const bashPrompt = status => `${mark(`D;${status}`)}${mark('A')}${CSI}?2004h~/thrush\r\r\n$ `;
const bashCommand = (line, output, status) => `${line}\r\n${CSI}?2004l\r${mark('C')}${output}${bashPrompt(status)}`;
const bashRun = line => `${line}\r\n${CSI}?2004l\r${mark('C')}`;
const clears = [["Homebrew's clear", `${CSI}H${CSI}2J${CSI}3J`], ["the system's clear", `${CSI}3J${CSI}H${CSI}2J`],
  ["jest's watch mode", `${CSI}2J${CSI}3J${CSI}H`]];
for (const [subject, variant, ...steps] of [
  ['ED 2', "at a two-line prompt, as zsh's ⌃L sends it",
    zshPrompt(0) + zshCommand('echo hi', 'hi\r\n', 0) + zshCommand('echo hi', 'hi\r\n', 0) + 'ech',
    `${CSI}H${CSI}2J${CSI}0m${CSI}27m${CSI}24m${CSI}J~/thrush\r\n% ech${CSI}K`, { checkpoint: 'subject' },
    zshCommand('o x; false', 'x\r\n', 1)],
  ['ED 2', "at a two-line prompt, as bash's ⌃L sends it",
    bashPrompt(0) + bashCommand('echo hi', 'hi\r\n', 0) + bashCommand('echo hi', 'hi\r\n', 0) + 'ech',
    `${CSI}H${CSI}2J~/thrush\r\r\n$ ech`, { checkpoint: 'subject' }, bashCommand('o x; false', 'x\r\n', 1)],
  ['ED 0', 'from the top at a two-line prompt', bashPrompt(0) + bashCommand('echo hi', 'hi\r\n', 0) + 'ech',
    `${CSI}H${CSI}J~/thrush\r\r\n$ ech`, { checkpoint: 'subject' }, bashCommand('o x; false', 'x\r\n', 1)],
  ['ED 2', "over a running command's prompt", bashPrompt(0) + bashCommand('echo hi', 'hi\r\n', 0)
    + `make\r\n${CSI}?2004l\r${mark('C')}1\r\n${CSI}H${CSI}2J`, { checkpoint: 'subject' },
    `2\r\n${bashPrompt(23)}`],
  ...clears.flatMap(([name, clear]) => [
    ['ED 2', `${name} in a running command`, bashPrompt(0) + bashCommand('echo hi', 'hi\r\n', 0)
      + bashRun('clear; echo ok') + clear + 'ok\r\n', { checkpoint: 'subject' }, bashPrompt(0)],
    ['ED 3', `${name} in a running command whose prompt scrolled into history`,
      bashPrompt(0) + bashRun('seq 6; clear; echo ok') + '1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n' + clear + 'ok\r\n',
      { checkpoint: 'subject' }, bashPrompt(0)],
  ]),
  ['ED 0', 'from the top in a running command', bashPrompt(0) + bashCommand('echo hi', 'hi\r\n', 0)
    + bashRun('clear; echo ok') + `${CSI}H${CSI}J` + 'ok\r\n', { checkpoint: 'subject' }, bashPrompt(0)],
  ['ED 0', "from the start of a running command's output", bashPrompt(0) + bashRun('make') + '1\r\n2\r\n'
    + `${CSI}2A${CSI}J` + '3\r\n', { checkpoint: 'subject' }, bashPrompt(0)],
  ['ED 2', 'on the alternate screen in a running command', bashPrompt(0) + bashCommand('echo hi', 'hi\r\n', 0)
    + bashRun('vim') + `${CSI}?1049h${CSI}H${CSI}2J~\r\n~`, { checkpoint: 'subject' }, `${CSI}?1049l${bashPrompt(0)}`],
]) addSized([20, 6], subject, variant, ...steps);

export const functionCases = cases;
