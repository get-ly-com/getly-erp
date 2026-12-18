import { test } from 'node:test';
import assert from 'node:assert/strict';
import { parsePresets, tipBase, tipFromPercent, tipChoices } from '@/lib/tips';

test('percent tip rounds to the cent', () => {
  assert.equal(tipFromPercent(33.33, 15), 5);
  assert.equal(tipFromPercent(10.05, 10), 1.01);
  assert.equal(tipFromPercent(0, 20), 0);
  assert.equal(tipFromPercent(-5, 20), 0);
});

test('tip base is before or after tax', () => {
  assert.equal(tipBase({ net: 100, total: 115 }, true), 100);
  assert.equal(tipBase({ net: 100, total: 115 }, false), 115);
});

test('choices list each preset with its amount', () => {
  assert.deepEqual(tipChoices(50, [10, 15, 20]), [
    { percent: 10, amount: 5 },
    { percent: 15, amount: 7.5 },
    { percent: 20, amount: 10 }
  ]);
});

test('presets from the settings form: sorted, unique, 1-4, within 0-100', () => {
  assert.deepEqual(parsePresets('20, 10,15,10'), { presets: [10, 15, 20] });
  assert.equal(parsePresets('').error, 'Give between 1 and 4 tip amounts');
  assert.equal(parsePresets('5,10,15,20,25').error, 'Give between 1 and 4 tip amounts');
  assert.equal(parsePresets('0,10').error, 'Each tip must be more than 0% and at most 100%');
  assert.equal(parsePresets('abc').error, 'Each tip must be more than 0% and at most 100%');
});
