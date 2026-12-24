import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { type DealWork, LOST_REASONS, byNextStep, doneCount, dueLabel, isoDay, steps, timeLeft } from '@/lib/partnerWork';
import { LESSONS } from '@/lib/partnerTraining';

const start = { agreed: false, payout: false, trained: false, listed: 0, demo: false, day: 0 };
const sql = readFileSync(new URL('../../supabase/migrations/9510_partner_start.sql', import.meta.url), 'utf8');

test('the checklist counts a step only when it is really done', () => {
  assert.equal(doneCount(start), 0);
  assert.equal(doneCount({ ...start, listed: 9 }), 0);
  assert.equal(doneCount({ ...start, listed: 10, agreed: true }), 2);
  assert.equal(steps(start).find((s) => !s.done)?.key, 'agreement');
});

test('a due day reads as people say it, whatever the hour', () => {
  assert.deepEqual(dueLabel('2027-01-10', '2027-01-10'), { text: 'Today', late: false });
  assert.deepEqual(dueLabel('2027-01-11', '2027-01-10'), { text: 'Tomorrow', late: false });
  assert.deepEqual(dueLabel('2027-01-09', '2027-01-10'), { text: '1 day late', late: true });
  assert.deepEqual(dueLabel('2027-04-01', '2027-03-01'), { text: 'In 31 days', late: false });
  assert.equal(dueLabel(null).text, '');
  assert.equal(isoDay(new Date(2027, 0, 5, 23, 59)), '2027-01-05');
});

test('the time left to accept a lead', () => {
  const now = new Date('2027-01-10T00:00:00Z');
  assert.equal(timeLeft('2027-01-12T00:00:00Z', now), '2 days left');
  assert.equal(timeLeft('2027-01-11T01:00:00Z', now), '25 hours left');
  assert.equal(timeLeft('2027-01-10T01:30:00Z', now), '1 hour left');
  assert.equal(timeLeft('2027-01-09T00:00:00Z', now), 'Less than an hour left');
});

test('the most urgent deal is first and lost ones are last, without changing the list given', () => {
  const work = (next_on: string | null): DealWork => ({ next_step: 'x', next_on, lost_reason: null, lost_note: null });
  const deals = [{ id: 'lost', stage: 'lost' }, { id: 'none', stage: 'won' }, { id: 'later', stage: 'demo' }, { id: 'now', stage: 'demo' }];
  const sorted = byNextStep(deals, { lost: work('2020-01-01'), none: work(null), later: work('2027-02-01'), now: work('2027-01-01') });
  assert.deepEqual(sorted.map((d) => d.id), ['now', 'later', 'none', 'lost']);
  assert.equal(deals[0].id, 'lost');
});

test('the page and the database agree on the reasons', () => {
  const inSql = /lost_reason in \(([^)]*)\)/.exec(sql)![1].split(',').map((s) => s.trim().replace(/'/g, ''));
  assert.deepEqual(inSql.sort(), Object.keys(LOST_REASONS).sort());
});

test('the training tells partners the free plan as it is, and never a price', () => {
  const trial = readFileSync(new URL('../lib/moduleTrial.ts', import.meta.url), 'utf8');   // it loads screens, so it is read, not imported
  const is = (name: string) => new RegExp(`${name} = (\\d+)`).exec(trial)![1];
  const text = LESSONS.flatMap((l) => l.points).join('\n');
  assert.match(text, new RegExp(`${is('TRIAL_PICKS')} modules of their choice free for ${is('TRIAL_DAYS')} days`));
  assert.doesNotMatch(text, /[$€£]\s?\d|\d+ ?%/);
});

test('contact details are shared only when someone ticks the box', () => {
  const page = readFileSync(new URL('../pages/start.tsx', import.meta.url), 'utf8');
  assert.match(page, /\[shareContact, setShareContact\] = useState\(false\)/);
  assert.match(page, /if \(partnerHelp && shareContact\)/);
});
