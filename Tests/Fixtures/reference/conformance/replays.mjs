// Replays. A client that falls behind or reconnects gets ThrushCore's replay in place of the output it
// missed, so a replay has to rebuild everything the live terminal holds, for a client running ThrushCore or
// the reference. For every recorded program, function case and stream, this takes ThrushCore's replay after
// every write and resize and resumes a terminal from it in each emulator.
//
// - A terminal resumed in ThrushCore is held to the live ThrushCore terminal: right after the replay, after
//   every later step, and at the end, with what a probe of hidden state shows.
// - A terminal resumed in the reference is held to the live ThrushCore terminal too, since that's the screen
//   the replay carries, place by place. It can differ only where the live reference already differs from
//   ThrushCore, where it still shows what the replay carried from ThrushCore in place of the live reference's,
//   in a known gap's case, in a case where it gives a character another width or rewraps around another cursor,
//   or by a link on an empty cell.
//   The README gives each rule's reason.
//
//   bun Tests/Fixtures/reference/conformance/replays.mjs --thrush .build/release/ConformanceRunner
//
// The check fails on any difference. The cases spread across a worker per core, and the report lists them
// the same way however many run.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { availableParallelism } from 'node:os';
import { resolve } from 'node:path';
import { parseArgs } from 'node:util';
import { Worker, isMainThread, parentPort, workerData } from 'node:worker_threads';
import { collect, create, perform, state } from './xterm.mjs';
import { functionCases } from './functions.mjs';
import { programCases } from './programs.mjs';
import { streamCases } from './streams.mjs';
import { Thrush, encodeCase } from './thrush.mjs';

const ESC = '\x1b', CSI = `${ESC}[`, DCS = `${ESC}P`, OSC = `${ESC}]`, ST = `${ESC}\\`;
// What one screen keeps that a checkpoint can't show, in parts so nothing a part prints hides another's.
const screen = [
  // The pen, the character set and a pending wrap, as the next character shows them. Then the pen as an
  // answer, the keyboard flags and each entry below them, and every mode either emulator might keep.
  `x${DCS}$qm${ST}${`${CSI}?u${CSI}<u`.repeat(8)}`
    + [4, 20].map(mode => `${CSI}${mode}$p`).join('')
    + [1, 3, 5, 6, 7, 8, 9, 12, 25, 45, 47, 66, 67, 69, 1000, 1001, 1002, 1003, 1004, 1005, 1006, 1007, 1015, 1016,
      1047, 1048, 1049, 2004, 2026, 2027, 2031].map(mode => `${CSI}?${mode}$p`).join(''),
  // The saved cursor: its place, pen, character set, origin mode and wraparound.
  `${ESC}8${CSI}6nx${CSI}?6$p${CSI}?7$p`,
  // The character set in each slot, where DEC graphics draw q as a line, then tab stops, as where each
  // tab lands.
  ['\x0f', '\x0e', `${ESC}n`, `${ESC}o`].map(shift => `${shift}q`).join('') + `\x0f\r${`\t${CSI}6n`.repeat(32)}`,
  // The scroll margins. CPR counts from the top margin in origin mode, so each margin row is saved, then
  // restored with origin mode off and reported.
  `${CSI}?6h${ESC}7${CSI}?6l${ESC}8${CSI}6n${CSI}?6h${CSI}999B${ESC}7${CSI}?6l${ESC}8${CSI}6n`,
];
// The probe runs on a copy of each terminal in parts, and each part ends with a visible checkpoint.
const probe = [
  // The text the cursor follows, which a combining mark joins and REP repeats. Any control ends it, so it
  // goes first. Then the colors programs set.
  `\u0301${CSI}b${OSC}10;?${ST}${OSC}11;?${ST}${OSC}12;?${ST}`
    + Array.from({ length: 256 }, (_, index) => `${OSC}4;${index};?${ST}`).join(''),
  // The screen the program is on, then the normal screen, which leaving the alternate one restores, and
  // the alternate one.
  ...screen,
  `${CSI}?1049l${screen[0]}`, ...screen.slice(1),
  `${CSI}?1049h${screen[0]}`, ...screen.slice(1),
].map(part => Buffer.from(part, 'utf8'));
const encodedProbe = probe.map(part => part.toString('base64'));

// Thrush declines a known gap's function on purpose, so a resumed reference that performs it has nothing of
// ThrushCore's to match. The ThrushCore side still resumes these cases exactly.
const knownGaps = new Set(Object.values(JSON.parse(readFileSync(
  resolve(import.meta.dir, '../../../ThrushConformanceTests/KnownGaps.json'), 'utf8'))).flatMap(gap => gap.cases));
// A replay prints each row's text and leaves each character's width to the terminal it resumes, so a reference
// that gives a character another width lays out the rest of the row elsewhere. The ThrushCore side still
// resumes these cases exactly.
const otherWidths = new Set(['print · emoji newer than Unicode 11']);
// The reference moves the cursor off its line when lines below it rewrap, and rewraps the cursor's line, which
// Thrush cuts at the new width for the program to redraw. So a reference resumed with ThrushCore's screen rewraps
// a later resize around another cursor than the live one, and corrupts other rows. The ThrushCore side still
// resumes these cases exactly.
const otherCursors = new Set(['resize · narrower with a soft wrap', 'resize · narrower with wide text']);

if (isMainThread) await check(); else work(workerData.thrush);

async function check() {
  const { values: options } = parseArgs({ options: { thrush: { type: 'string' } } });
  assert(options.thrush, 'Pass --thrush with a release build of ConformanceRunner');

  const started = performance.now();
  const cases = [...programCases(resolve(import.meta.dir, '..')), ...functionCases, ...streamCases];
  const results = await resumeCases(cases, resolve(options.thrush));
  let points = 0, failed = 0;
  for (const [index, testCase] of cases.entries()) {
    const result = results[index];
    assert(!result.crashed, `ThrushCore crashed running ${testCase.program ?? testCase.name}: ${result.crashed}`);
    points += result.points;
    for (const [side, groups] of Object.entries(result.divergent ?? {})) {
      for (const { 'after steps': steps, at, differences } of groups) {
        failed++;
        console.error(`${testCase.program ?? testCase.name}, ${side} resumed after steps ${steps}, differs at ${at}:\n${differences.map(line => `  ${line}`).join('\n')}`);
      }
    }
  }
  log(`Resumed ${points} replays of ${cases.length} cases in ThrushCore and the reference in ${seconds(performance.now() - started)}`);
  if (failed) {
    log(`${failed} groups of replays resume differently`);
    process.exit(1);
  }
  log('Every replay resumes as the live terminal shows');
  // The reference's browser theme service keeps a handle open, so leave explicitly.
  process.exit(0);
}

/**
 * Hands the cases out in order to a worker per core as each finishes one, so the long programs at the
 * front start first, and returns every case's result in case order.
 */
function resumeCases(cases, executable) {
  const results = [];
  let handed = 0, finished = 0;
  return new Promise((done, fail) => {
    const workers = Array.from({ length: Math.min(availableParallelism(), cases.length) }, () => {
      const worker = new Worker(import.meta.path, { workerData: { thrush: executable } });
      worker.on('error', fail);
      worker.on('message', ({ index, result }) => {
        results[index] = result;
        if (++finished < cases.length) return hand(worker);
        for (const each of workers) each.terminate();
        done(results);
      });
      hand(worker);
      return worker;
    });
  });

  function hand(worker) {
    if (handed < cases.length) worker.postMessage({ index: handed, testCase: cases[handed++] });
  }
}

/** A worker resumes each case it's handed in its own ConformanceRunner. */
function work(executable) {
  const thrush = new Thrush(executable);
  parentPort.on('message', async ({ index, testCase }) => {
    parentPort.postMessage({ index, result: await resumeCase(thrush, testCase) });
  });
}

/**
 * Where terminals resumed from ThrushCore's replays of one case differ from the live ThrushCore terminal, in
 * ThrushCore and in the reference, as `{ points, divergent? }`, or `{ crashed }`.
 */
async function resumeCase(thrush, testCase) {
  const result = await thrush.request({ replays: encodeCase(testCase), probe: encodedProbe });
  if (result.crashed) return result;
  const sides = {
    thrush: grouped(Object.fromEntries(result.replays.filter(replay => replay.divergence)
      .map(replay => [replay.step, replay.divergence]))),
    reference: [knownGaps, otherWidths, otherCursors].some(cases => cases.has(testCase.name)) ? [] : grouped(referenceDivergences(testCase, result)),
  };
  const divergent = Object.fromEntries(Object.entries(sides).filter(([, groups]) => groups.length));
  return { points: result.replays.length, ...(Object.keys(divergent).length && { divergent }) };
}

/**
 * Resumes a reference terminal from each of ThrushCore's replays, and returns where each first differs from
 * the live ThrushCore terminal in a way a live reference terminal doesn't. The reference can't be copied,
 * so the probe runs at the end only.
 */
function referenceDivergences({ steps, size, palette, unicode }, { replays, shown: thrushShown, end: thrushEnd }) {
  const acting = steps.flatMap((step, index) => step.checkpoint ? [] : [index]);
  const thrushSteps = new Map(acting.map((index, position) => [index, thrushShown[position]]));
  // The live reference: what each step showed, and the focus where each replay was taken.
  const live = create(size, palette, unicode), liveReplies = collect(live);
  const shown = new Map(), focus = new Map();
  let focused = false;
  for (const index of acting) {
    focused = steps[index].focus ?? focused;
    focus.set(index, focused);
    shown.set(index, shownAfter(live, perform(live, steps[index]), index, liveReplies));
  }
  const end = finish(live, liveReplies);
  live.dispose();

  const divergences = {};
  for (const replay of replays) {
    const resumed = create(replay.live.size, palette, unicode);
    try {
      const divergence = resume(resumed, collect(resumed), replay);
      if (divergence) divergences[replay.step] = divergence;
    } finally {
      resumed.dispose();
    }
  }
  return divergences;

  function resume(resumed, replies, replay) {
    perform(resumed, { focus: focus.get(replay.step) });
    const error = perform(resumed, { write: Buffer.from(replay.bytes, 'base64') });
    // Turning focus reporting on reports focus, so the program hears the resumed client's focus.
    const report = replay.live.modes.sendFocus ? `${CSI}${focus.get(replay.step) ? 'I' : 'O'}` : '';
    // A client hears a bell or a notification only as the program sends it, never again from a replay.
    const { replies: sent, bells, notifications } = replies();
    const differences = [...(error ? [`error: ${error}`] : []),
      ...(sent !== report ? [`replies: live ${printable(report)}, resumed ${printable(sent)}`] : []),
      ...(bells ? [`bells: live none, resumed ${bells}`] : []),
      ...(notifications ? [`notifications: live none, resumed ${notifications.length}`] : []),
      ...unexplained([replay.live], [shown.get(replay.step)], [full(resumed, 'replay')])];
    if (differences.length) return { at: 'replay', differences };
    const carried = carriedFrom(replay.live, shown.get(replay.step));
    for (const index of acting.filter(index => index > replay.step)) {
      const now = shownAfter(resumed, perform(resumed, steps[index]), index, replies);
      const later = unexplained([thrushSteps.get(index)], [shown.get(index)], [now], carried);
      if (later.length) return { at: `step ${index}`, differences: later };
      keepCarried(carried, now, shown.get(index));
    }
    const atEnd = unexplained(thrushEnd, end, finish(resumed, replies), carried);
    if (atEnd.length) return { at: 'end', differences: atEnd };
  }
}

/**
 * Where resumed checkpoints differ from ThrushCore's, place by place. A place where the live reference already
 * differs from ThrushCore is left out, since the live comparison lists it with its reason, and so is one where
 * the live reference shows what the resumed one does, since that's the reference's own way with the same output.
 * So is a place where the resumed reference still shows what the replay carried in place of the live reference's.
 */
function unexplained(thrush, reference, resumed, carried = new Map()) {
  return resumed.flatMap((checkpoint, index) => {
    const links = checkpoint.links?.map(withoutReplayID);
    if ([thrush[index], reference[index]].some(other => Bun.deepEquals({ ...checkpoint, links }, other))) return [];
    const [t, x, r] = [thrush[index], reference[index], checkpoint].map(each => each && places(each));
    const part = checkpoint.name.startsWith('probe') ? `${checkpoint.name} ` : '';
    return [...new Set([...t.keys(), ...r.keys()])]
      .filter(place => r.get(place) !== t.get(place) && (!x || !shows(reference[index], place) || x.get(place) === t.get(place)))
      .filter(place => !carried.has(place) || carried.get(place).resumed !== r.get(place))
      .map(place => `${part}${place}: live ${shownAt(place, t)}, resumed ${shownAt(place, r)}`
        + (x ? `, reference ${shownAt(place, x)}` : ''));
  });
}

/**
 * A checkpoint as what it shows at each place: each field, each row's wrap, mark and cell, and each reply by the
 * query it answers, leaving out a place that holds its default. A cell names its link by target, and the id
 * a replay gives a link without one reads as none, so neither link numbers nor replay ids differ. An empty
 * cell holds no link, as in ThrushCore, since it has no text to show one.
 */
function places({ name, cursor, modes, replies = '', active, normal, links = [], ...fields }) {
  const result = new Map();
  for (const [field, value] of Object.entries(fields)) result.set(field, JSON.stringify(value));
  for (const [group, values] of Object.entries({ cursor, modes })) {
    for (const [field, value] of Object.entries(values)) result.set(`${group}.${field}`, String(value));
  }
  const kinds = new Map();
  for (const reply of replies.match(/\x1b[P\]][^\x07\x1b]*(?:\x07|\x1b\\)?|\x1b?[^\x1b]+/g) ?? []) {
    // A mode or color answers by its number, and any other answer by its kind and order.
    const numbered = /^\x1b\[(\??\d+);\d\$y$|^\x1b\](\d+(?:;\d+)?);/.exec(reply);
    const kind = reply.replace(/[\d;:]+/g, '#');
    kinds.set(kind, (kinds.get(kind) ?? 0) + 1);
    const query = numbered ? (numbered[1] ? `mode ${numbered[1]}` : `color ${numbered[2]}`) : `${kind} ${kinds.get(kind)}`;
    result.set(`replies ${printable(query)}`, printable(reply));
  }
  for (const [screen, parts] of Object.entries({ active, normal })) {
    for (const [part, lines] of Object.entries(parts ?? {})) {
      if (part === 'history') result.set(`${screen}.history.count`, String(lines.length));
      lines.forEach(({ wrapped, mark, cells }, index) => {
        // History lines count back from the newest, so one missing line doesn't shift every other.
        const row = `${screen}.${part}[${part === 'history' ? index - lines.length : index}]`;
        if (wrapped) result.set(`${row}.wrapped`, 'true');
        if (mark) result.set(`${row}.mark`, mark);
        cells.forEach(([text, width, style], column) => {
          const shown = text ? style : style.replace(/ ?link=\d+/, '');
          if (!text && width === 1 && !shown) return;
          const target = shown.replace(/link=(\d+)/, (_, number) => `link=${withoutReplayID(links[number - 1])}`);
          result.set(`${row}[${column}]`, `${text ? JSON.stringify(text) : 'empty'}${width === 1 ? '' : ` width ${width}`}${target ? ` {${target}}` : ''}`);
        });
      });
    }
  }
  return result;
}

/**
 * The places where the live reference differed from ThrushCore when a replay was taken, each with ThrushCore's
 * value, which the replay gave the resumed reference, and the live reference's. ThrushCore can change one later
 * where the reference leaves it alone, as when erasing a row ends the next row's join, so the resumed reference
 * can keep it.
 */
function carriedFrom(thrush, reference) {
  const [t, x] = [cutTo(thrush, reference), reference].map(places);
  return new Map([...new Set([...t.keys(), ...x.keys()])]
    .filter(place => t.get(place) !== x.get(place))
    .map(place => [place, { resumed: t.get(place), live: x.get(place) }]));
}

/** `checkpoint` with only the parts of each screen `other` shows, so it indexes no history `other` leaves out. */
function cutTo(checkpoint, other) {
  const parts = screen => checkpoint[screen]
    && Object.fromEntries(Object.entries(checkpoint[screen]).filter(([part]) => other[screen]?.[part] !== undefined));
  return { ...checkpoint, active: parts('active'), normal: parts('normal') };
}

/**
 * Drops each carried place where either reference now shows something else, such as a row that scrolled,
 * so a later value that only matches by chance is never taken for one the replay carried.
 */
function keepCarried(carried, resumed, live) {
  if (!carried.size) return;
  const [r, x] = [resumed, live].map(places);
  for (const [place, { resumed: value, live: before }] of carried) {
    if ((shows(resumed, place) && r.get(place) !== value) || (shows(live, place) && x.get(place) !== before)) carried.delete(place);
  }
}

/** Whether a checkpoint covers a place, since one taken after a step shows only the visible rows. */
function shows(checkpoint, place) {
  const [screen, part] = place.split(/[.[]/);
  return !['active', 'normal'].includes(screen) || checkpoint[screen]?.[part] !== undefined;
}

function withoutReplayID(link) { return link.replace(/^thrush-replay-\d+;/, ';'); }

function shownAt(place, places) {
  return places.get(place) ?? (place.endsWith(']') ? 'blank' : place.endsWith('wrapped') ? 'false' : 'none');
}

function printable(bytes) { return bytes ? bytes.replaceAll(ESC, 'ESC').replaceAll('\x07', ' BEL') : 'none'; }

/** What a step showed, with what it sent back and what the reference threw. */
function shownAfter(t, error, index, replies) {
  return { ...state(t, `step ${index}`, 'visible', replies()), ...(error && { error }) };
}

function full(t, name) { return state(t, name); }

/** The full state at the end, then what each part of the probe shows. */
function finish(t, replies) {
  const checkpoints = [full(t, 'end')];
  replies();
  probe.forEach((part, index) => {
    perform(t, { write: part });
    checkpoints.push(state(t, `probe ${index + 1}`, 'visible', replies()));
  });
  return checkpoints;
}

/** Divergences by the step each replay follows, with the steps of identical ones listed together. */
function grouped(divergences) {
  const groups = new Map();
  for (const [step, divergence] of Object.entries(divergences)) {
    const key = JSON.stringify(divergence);
    groups.set(key, [...groups.get(key) ?? [], step]);
  }
  return [...groups].map(([key, steps]) => ({ 'after steps': steps.join(' '), ...JSON.parse(key) }));
}

function seconds(milliseconds) { return `${(milliseconds / 1000).toFixed(1)} s`; }
function log(message) { console.error(message); }
