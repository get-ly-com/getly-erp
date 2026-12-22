import test from 'node:test';
import assert from 'node:assert/strict';
import { actionsFor, approvalPage, relTime, whatHappens } from '@/lib/platformApprovals';

test('inbox buttons only call what each source allows', () => {
  assert.deepEqual(actionsFor({ kind: 'eng_change', detail: { ready: true } }), ['approve', 'reject']);
  // not ready: no Approve button (eng_change_approve would refuse anyway)
  assert.deepEqual(actionsFor({ kind: 'eng_change', detail: { ready: false } }), ['reject']);
  assert.deepEqual(actionsFor({ kind: 'support_ready', detail: {} }), ['begin', 'cancel']);
  assert.deepEqual(actionsFor({ kind: 'support_pending', detail: {} }), ['cancel']);
  assert.deepEqual(actionsFor({ kind: 'contract_quote', detail: {} }), ['open']);
  // only the company decides its own AI ideas and agent levels
  assert.deepEqual(actionsFor({ kind: 'agent_ideas', detail: { count: 3 } }), []);
  assert.deepEqual(actionsFor({ kind: 'agent_levels', detail: {} }), []);
  assert.deepEqual(actionsFor({ kind: 'agent_approval', detail: {} }), ['approve', 'reject']);
});

test('what happens, in a sentence', () => {
  assert.match(whatHappens({ kind: 'eng_change', detail: { ready: false, missing: ['tests', 'review'] } }), /Still needed: tests; review/);
  assert.match(whatHappens({ kind: 'support_ready', detail: { minutes: 30 } }), /a 30-minute read-only view/);
  assert.match(whatHappens({ kind: 'support_ready', detail: {} }), /approved a read-only view/);
  assert.match(whatHappens({ kind: 'lifecycle_draft', detail: {} }), /Nothing is sent/);
});

test('times in words', () => {
  const now = Date.parse('2026-12-06T12:00:00Z');
  assert.equal(relTime('2026-12-06T15:00:00Z', now), 'in 3 hours');
  assert.equal(relTime('2026-12-04T12:00:00Z', now), '2 days ago');
  assert.equal(relTime('2026-12-06T11:59:50Z', now), '1 minute ago');
  assert.equal(relTime(null, now), '');
  assert.equal(relTime('not a date', now), '');
});

test('only rows with a page here can be opened', () => {
  assert.equal(approvalPage({ evidence: { screen: 'contracts' } }), '/dashboard/platform/money?tab=contracts');
  assert.equal(approvalPage({ evidence: { screen: 'companies' } }), '/dashboard/platform?tab=companies');
  for (const screen of ['engineering', 'agent_runs', 'account', undefined]) assert.equal(approvalPage({ evidence: { screen } }), null);
});
