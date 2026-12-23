import test from 'node:test';
import assert from 'node:assert/strict';
import { entryLine, reasonProblems, stopHeadline } from '@/lib/aiStop';

test('stopping needs a reason, starting again does not', () => {
  assert.ok(reasonProblems('  ab ', true));
  assert.equal(reasonProblems('abc', true), null);
  assert.equal(reasonProblems('', false), null);
  assert.ok(reasonProblems('x'.repeat(501), false));
});

test('the headline says who is stopped', () => {
  assert.match(stopHeadline({ active: true, companies_stopped: 0 }), /stopped in every company/);
  assert.equal(stopHeadline({ active: false, companies_stopped: 0 }), 'AI agents are allowed to run.');
  assert.equal(stopHeadline({ active: false, companies_stopped: 1 }), 'AI agents are allowed to run, except in 1 company that has stopped its own.');
  assert.equal(stopHeadline({ active: false, companies_stopped: 2 }), 'AI agents are allowed to run, except in 2 companies that have stopped their own.');
});

test('history lines name the person and the reason when there is one', () => {
  const at = '2026-12-23T10:00:00Z';
  assert.equal(entryLine({ action: 'stop', reason: 'Wrong emails', by: 'a@b.test', at }), 'Stopped by a@b.test: Wrong emails');
  assert.equal(entryLine({ action: 'resume', reason: null, by: null, at }), 'Started again by an account that no longer exists');
});
