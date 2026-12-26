import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { type FileRow, KINDS, bankFile, messages, notSentRefs, reasonText, waitingText } from '@/lib/partnerScale';

const sql = readFileSync(new URL('../../supabase/migrations/9540_partner_scale.sql', import.meta.url), 'utf8');
const row: FileRow = { reference: 'EJ-1A2B3C4D', partner: 'Sara Accounts', account_name: 'Sara Khan', method: 'bank', amount: 100, currency: 'GBP', changed: false, shown: true, details: 'Test Bank\nGB00 1234' };

test('the bank file has one line for each payment', () => {
  const { lines, left } = bankFile([row]);
  assert.deepEqual(lines[1], ['EJ-1A2B3C4D', 'Sara Khan', 'Test Bank, GB00 1234', '100.00', 'GBP', 'Sara Accounts']);
  assert.equal(left.length, 0);
});

test('an account changed after the start never reaches the file', () => {
  const { lines, left } = bankFile([row, { ...row, reference: 'EJ-00000000', changed: true, details: null }]);
  assert.equal(lines.length, 2);
  assert.deepEqual(left.map((r) => r.reference), ['EJ-00000000']);
});

test('references are read once each, in any case', () => {
  assert.deepEqual(notSentRefs(' ej-1a2b3c4d,\nEJ-1A2B3C4D ', [row]), { refs: ['EJ-1A2B3C4D'], wrong: [] });
  assert.deepEqual(notSentRefs('', [row]), { refs: [], wrong: [] });
});

test('a mistyped reference is never dropped quietly', () => {
  assert.deepEqual(notSentRefs('EJ-1A2B3C4D EJ-00FF00F', [row]), { refs: ['EJ-1A2B3C4D'], wrong: ['EJ-00FF00F'] });
});

test('every reason the database gives is explained', () => {
  const reasons = [...sql.matchAll(/v_why := v_why \|\| '(\w+)'/g)].map((m) => m[1]);
  assert.equal(reasons.length, 6);
  for (const r of reasons) assert.notEqual(reasonText([r]), r);
});

test('the kinds are the ones the database takes', () => {
  const kinds = sql.match(/check \(kind in \(('accountant'[^)]*)\)\)/)![1].replace(/'/g, '').split(', ');
  assert.deepEqual(Object.keys(KINDS), kinds);
});

test('every message carries the link and says the partner is paid', () => {
  for (const kind of Object.keys(KINDS) as (keyof typeof KINDS)[]) for (const m of messages(kind, 'https://x.test/p/abc')) {
    assert.ok(m.text.includes('https://x.test/p/abc'));
    assert.ok(m.text.includes('I earn a commission'));
  }
});

test('nothing is said about partners who are not waiting', () => {
  const none = { changed: 0, held: 0, no_details: 0, small: 0 };
  assert.deepEqual(waitingText(none, { min_payout: 25, payout_wait_days: 3 }), []);
  assert.equal(waitingText({ ...none, small: 1 }, { min_payout: 25, payout_wait_days: 3 })[0], '1 partner owed less than $25. It is added to their next payout.');
});
