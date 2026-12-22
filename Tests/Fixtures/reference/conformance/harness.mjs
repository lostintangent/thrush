// The conformance harness. It runs every case through the pinned reference emulator and writes the
// cases the Swift tests run through ThrushCore.
//
//   bun Tests/Fixtures/reference/conformance/harness.mjs [--check]
//
// `--check` regenerates every case in memory and fails if a checked-in file would change.
import assert from 'node:assert/strict';
import { readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import * as reference from './xterm.mjs';
import { functionCases } from './functions.mjs';
import { programCases } from './programs.mjs';
import { streamCases } from './streams.mjs';
import { Pool, pack, withEnd } from './state.mjs';

const check = process.argv.includes('--check');
const tests = resolve(import.meta.dir, '../../../ThrushConformanceTests');
const corpora = { functions: functionCases, programs: programCases(resolve(import.meta.dir, '..')), streams: streamCases };
for (const [corpus, cases] of Object.entries(corpora)) {
  const names = cases.map(testCase => testCase.name);
  assert.equal(new Set(names).size, names.length, `${corpus} case names must be unique`);
}

// The reference's checkpoints, and which of its handlers each case reached.
const runs = Object.fromEntries(Object.entries(corpora).map(([corpus, cases]) =>
  [corpus, cases.map(testCase => ({ testCase, ...reference.run(testCase, { observe: true }) }))]));

// Every handler the reference registers must be reached by some function case.
const reached = new Set(runs.functions.flatMap(run => [...run.identities]));
const uncovered = reference.registered().filter(identity => !reached.has(identity));
assert.deepEqual(uncovered, [], 'Every registered control function needs a function case');

// A case where the reference throws is a reference defect, and needs a reason why Thrush's result is right.
const defects = JSON.parse(readFileSync(join(tests, 'ReferenceDefects.json'), 'utf8'));
const threw = Object.values(runs).flat().filter(run => run.checkpoints.some(checkpoint => checkpoint.error));
assert.deepEqual(threw.map(run => run.testCase.name).filter(name => !defects[name]), [],
  'The reference threw in these cases. List each in ReferenceDefects.json with a reason');

for (const [corpus, corpusRuns] of Object.entries(runs)) {
  const path = join(tests, 'Cases', `${corpus}.json`), contents = caseFile(corpusRuns);
  if (check) assert(contents === readFileSync(path, 'utf8'), `Regenerating would change ${path}`);
  else writeFileSync(path, contents);
}
console.error(check ? 'Every case is current' : 'Wrote every case');
// The reference's browser theme service keeps a handle open, so leave explicitly.
process.exit(0);

function caseFile(corpusRuns) {
  const pools = { cells: new Pool(), lines: new Pool() };
  const cases = corpusRuns.map(({ testCase, checkpoints }) =>
    JSON.stringify(encodeCase(testCase, checkpoints.map(checkpoint => pack(checkpoint, pools)))));
  return `{\n"cells": [\n${pools.cells.values.map(cell => JSON.stringify(cell)).join(',\n')}\n],\n`
    + `"lines": [\n${pools.lines.values.map(line => JSON.stringify(line)).join(',\n')}\n],\n`
    + `"cases": [\n${cases.join(',\n')}\n]\n}\n`;
}

/** A case for Swift, with its writes in base64 and the reference's checkpoints. */
function encodeCase({ name, subject, size, palette, unicode, steps }, expected) {
  return { name, subject, size, ...(palette && { palette }), ...(unicode && { unicode }),
    steps: withEnd(steps).map(step => step.write ? { write: Buffer.from(step.write).toString('base64') } : step), expected };
}
