import assert from 'node:assert/strict';
import test from 'node:test';
import { documentLines } from '../lib/documentLines.ts';

test('keeps a list of lines as it is', () => {
  const lines = [{ description: 'Paper' }];
  assert.equal(documentLines(lines), lines);
});

test('gives an empty list when the saved lines are not a list', () => {
  for (const bad of [{}, null, undefined, '', 0]) assert.deepEqual(documentLines(bad), []);
});
