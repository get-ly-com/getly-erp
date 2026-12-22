import test from 'node:test';
import assert from 'node:assert/strict';
import type { Policy } from '@/lib/companyLifecycle';
import { STATES, allowedMoves, moveWarning, policyProblems, retentionLines, sameName, setStateProblems } from '@/lib/companyLifecycle';

const policy: Policy = { trial_days: 14, past_due_days: 14, suspended_days: 30, export_window_days: 30, deletion_grace_days: 30, erase_after_days: 30 };

test('moves match the database: closing only from the export window, closed only reopens for export', () => {
  assert.deepEqual(allowedMoves('export_window'), ['active', 'past_due', 'suspended', 'deleted']);
  assert.ok(!allowedMoves('active').includes('deleted'));
  assert.ok(!allowedMoves('past_due').includes('deleted'));
  assert.deepEqual(allowedMoves('deleted'), ['export_window']);
  assert.ok(allowedMoves('active').includes('trial'));
  assert.ok(!allowedMoves('active').includes('active'));
});

test('retention lines state every period in days, singular when one', () => {
  const lines = retentionLines({ ...policy, erase_after_days: 1 });
  assert.equal(lines.length, 6);
  assert.match(lines[0], /14 days/);
  assert.match(lines[4], /30 days and the owner can cancel/);
  assert.match(lines[5], /kept 1 day and then erased/);
});

test('policy form: whole days within each range', () => {
  const ok = { trial_days: '14', past_due_days: '14', suspended_days: '30', export_window_days: '30', deletion_grace_days: '30', erase_after_days: '0' };
  assert.equal(policyProblems(ok), null);
  const bad = policyProblems({ ...ok, trial_days: '1.5', export_window_days: '3', deletion_grace_days: '29', erase_after_days: '' });
  assert.deepEqual(Object.keys(bad || {}).sort(), ['deletion_grace_days', 'erase_after_days', 'export_window_days', 'trial_days']);
  assert.equal(bad?.export_window_days, 'Between 7 and 180 days.');
});

test('set state form and typed-name confirmation', () => {
  assert.equal(setStateProblems('active', 'past_due', 'Invoice unpaid'), null);
  assert.deepEqual(Object.keys(setStateProblems('active', 'deleted', 'x') || {}).sort(), ['reason', 'state']);
  assert.ok(sameName('  acme co ', 'Acme Co'));
  assert.ok(!sameName('Acme', 'Acme Co'));
});

test('every move that takes access away asks first, naming the company', () => {
  const asks = STATES.filter((s) => moveWarning(s, 'Acme Co'));
  assert.deepEqual(asks, ['past_due', 'suspended', 'export_window', 'deleted']);
  for (const s of asks) assert.match(moveWarning(s, 'Acme Co') || '', /Acme Co/);
});
