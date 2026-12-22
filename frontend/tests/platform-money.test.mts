import test from 'node:test';
import assert from 'node:assert/strict';
import type { BridgeMonth, Ratio } from '@/lib/platformMoney';
import {
  bridgeCheck, bridgeSteps, cohortCell, costProblems, gateText, monthLabel, movementsHeadline, ratioText, termsProblems
} from '@/lib/platformMoney';

const ratio = (num: number, den: number, accounts: number): Ratio =>
  ({ num, den, accounts, small: accounts < 5, value: accounts >= 5 && den > 0 ? Math.round((num / den) * 10000) / 10000 : null });

const month = (over: Partial<BridgeMonth> = {}): BridgeMonth => ({
  month: '2026-11', end_day: '2026-11-30', partial: false,
  start: 700, new: 0, expansion: 0, contraction: 80, churn: 300, reactivation: 0, end: 320,
  recount_end: 320, off_by: 0, internal_off_by: 0, continuity_off_by: 0, recount_pending: false,
  start_accounts: 4, end_accounts: 3, new_accounts: 0, expanded_accounts: 0, contracted_accounts: 1, churned_accounts: 1, reactivated_accounts: 0,
  grr: ratio(320, 700, 4), nrr: ratio(320, 700, 4), logo_churn: ratio(1, 4, 4), arpa: ratio(320, 3, 3),
  ...over
});

test('small-number rule: under 5 companies shows counts, never a percentage', () => {
  assert.deepEqual(ratioText(ratio(320, 700, 4)), { main: '$320 of $700', detail: '4 companies; under 5, no percentage' });
  assert.equal(ratioText(ratio(1, 4, 4), 'count').main, '1 of 4');
  assert.equal(ratioText(ratio(320, 3, 3), 'usd').main, '$320');
  assert.equal(ratioText(ratio(320, 3, 3), 'usd').detail, 'Across 3 companies; under 5, no average');
  assert.equal(ratioText(ratio(0, 0, 0)).main, '—');
});

test('from 5 companies the ratio is shown', () => {
  assert.equal(ratioText(ratio(650, 1550, 6)).main, '41.9%');
  assert.equal(ratioText(ratio(2, 6, 6), 'count').main, '33.3%');
  assert.equal(ratioText(ratio(1570, 6, 6), 'usd').main, '$261.67');
});

test('a balanced bridge says it adds up', () => {
  assert.equal(bridgeCheck(month()).state, 'ok');
  assert.equal(bridgeCheck(month()).text, 'Adds up to the cent');
  assert.equal(bridgeCheck(month({ off_by: null, recount_end: null })).text, 'Adds up (no daily number kept to check against)');
});

test('a bridge that does not add up is reported with the amount, whichever check fails', () => {
  assert.deepEqual(bridgeCheck(month({ off_by: -10 })), { state: 'off', offBy: -10, text: 'Does not add up: off by $10' });
  assert.equal(bridgeCheck(month({ internal_off_by: 0.5 })).text, 'Does not add up: off by $0.50');
  assert.equal(bridgeCheck(month({ continuity_off_by: 25 })).text, 'Does not add up: off by $25');
  // a recount difference while the daily numbers are being rebuilt is "being checked", not hidden and not alarming
  assert.equal(bridgeCheck(month({ off_by: 40, recount_pending: true })).state, 'pending');
  // but an internal difference is never excused by a rebuild
  assert.equal(bridgeCheck(month({ internal_off_by: 3, recount_pending: true })).state, 'off');
});

test('bridge steps add up from start to end', () => {
  const m = month({ start: 320, new: 600, reactivation: 400, end: 1320, contraction: 0, churn: 0 });
  const steps = bridgeSteps(m);
  const total = steps.filter((s) => s.sign !== 0).reduce((t, s) => t + s.sign * s.amount, steps[0].amount);
  assert.equal(total, steps[steps.length - 1].amount);
  assert.deepEqual(steps.map((s) => s.key), ['start', 'new', 'expansion', 'reactivation', 'contraction', 'churn', 'end']);
});

test('headline in one sentence', () => {
  const base = { environment: 'live' as const, as_of: null, rebuilding_from: null, cohorts: [], movers: [],
    trailing_12: { from_month: '2025-12', to_month: '2026-12', kept_accounts: 0, grr: ratio(0, 0, 0), nrr: ratio(0, 0, 0) } };
  assert.equal(movementsHeadline({ ...base, months: [month({ start: 0, end: 0, churn: 0, contraction: 0 })] }), '$0 a month. No signed contracts yet, so nothing has moved.');
  assert.equal(movementsHeadline({ ...base, months: [month()] }), '$320 a month, down $380 in Nov 2026.');
  assert.equal(movementsHeadline({ ...base, months: [month({ partial: true, start: 320, end: 320 })] }), '$320 a month, unchanged so far this month.');
});

test('gated numbers are withheld with their reasons', () => {
  assert.deepEqual(gateText({ status: 'not_enough', value: null, needs: ['Enter hosting for 2026-11'], kind: 'actual', parts: {} }, 'pct'),
    { value: null, needs: ['Enter hosting for 2026-11'], kind: 'actual' });
  assert.equal(gateText({ status: 'ok', value: 0.8948, needs: [], kind: 'actual', parts: {} }, 'pct').value, '89.5%');
  assert.equal(gateText({ status: 'ok', value: 13.41, needs: [], kind: 'actual', parts: {} }, 'months').value, '13.4 months');
  assert.equal(gateText({ status: 'ok', value: 10738, needs: [], kind: 'estimate', parts: {} }, 'usd').kind, 'estimate');
  assert.deepEqual(gateText(null, 'usd').needs, ['Not loaded']);
});

test('finance short forms from the database are spelled out', () => {
  assert.deepEqual(gateText({ status: 'not_enough', value: null, needs: ['CAC', 'ARPA from at least 5 paying companies'], kind: 'actual', parts: {} }, 'usd').needs,
    ['The cost to win a customer', 'Average revenue per customer from at least 5 paying companies']);
});

test('cohort cells: percentage from 5 companies, counts below', () => {
  assert.equal(cohortCell({ kept: 5, mrr: 970, nrr: ratio(970, 1550, 6) }, 6), '62.6%');
  assert.equal(cohortCell({ kept: 1, mrr: 600, nrr: ratio(600, 600, 1) }, 1), '1 of 1');
});

test('cost form', () => {
  const now = new Date(Date.UTC(2026, 11, 6));
  assert.deepEqual(costProblems({ month: '2026-11', amount: '120' }, now), {});
  assert.deepEqual(costProblems({ month: '2026-11', amount: '' }, now), {});   // blank clears the line
  assert.equal(costProblems({ month: '2027-01', amount: '1' }, now).month, 'That month has not started.');
  assert.equal(costProblems({ month: '2026-13', amount: '1' }, now).month, 'Like 2026-12.');
  assert.ok(costProblems({ month: '2026-11', amount: '-1' }, now).amount);
  assert.ok(costProblems({ month: '2026-11', amount: 'abc' }, now).amount);
  assert.ok(costProblems({ month: '2026-11', amount: '1', note: 'x'.repeat(501) }, now).note);
});

test('contract terms form', () => {
  const ok = { kind: 'change', effective_on: '2026-11-15', monthly: '1500', list_monthly: '', seats: '', reason: 'Upgrade' };
  assert.deepEqual(termsProblems(ok, '2026-06-01', '2026-12-06'), {});
  assert.ok(termsProblems({ ...ok, effective_on: '2026-12-07' }, '2026-06-01', '2026-12-06').effective_on);
  assert.equal(termsProblems({ ...ok, effective_on: '2026-05-01' }, '2026-06-01', '2026-12-06').effective_on, 'The change is before the contract started.');
  assert.ok(termsProblems({ ...ok, reason: 'x' }, null, '2026-12-06').reason);
  assert.ok(termsProblems({ ...ok, seats: '2.5' }, null, '2026-12-06').seats);
  assert.equal(termsProblems({ ...ok, monthly: '' }, null, '2026-12-06').monthly, 'Change the price, the price asked or the seats.');
  // a correction has no day
  assert.deepEqual(termsProblems({ ...ok, kind: 'correction', effective_on: '' }, null, '2026-12-06'), {});
});

test('month labels', () => {
  assert.equal(monthLabel('2026-11'), 'Nov 2026');
  assert.equal(monthLabel('bad'), 'bad');
});
