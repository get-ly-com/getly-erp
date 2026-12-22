import test from 'node:test';
import assert from 'node:assert/strict';
import { allowedStatuses, change, contractProblems, funnelSteps, runwayLine } from '@/lib/platformRevenue';

test('change against the previous period', () => {
  assert.deepEqual(change(120, 100), { pct: 20, word: 'up' });
  assert.deepEqual(change(80, 100), { pct: -20, word: 'down' });
  assert.deepEqual(change(5, 5), { pct: 0, word: 'flat' });
  // nothing before: no percentage, never "infinity"
  assert.deepEqual(change(3, 0), { pct: null, word: 'new' });
  assert.deepEqual(change(0, 0), { pct: null, word: 'none' });
});

test('funnel steps keep the share of the first step', () => {
  assert.deepEqual(funnelSteps({ signed_up: 10, activated: 4, contract: 1 }), [
    { label: 'Signed up', n: 10, pct: 100 },
    { label: 'Did real work', n: 4, pct: 40 },
    { label: 'Under contract', n: 1, pct: 10 }
  ]);
  assert.deepEqual(funnelSteps({ signed_up: 0, activated: 0, contract: 0 }).map((s) => s.pct), [null, null, null]);
});

test('runway reads in plain words', () => {
  assert.equal(runwayLine({ cash: null, runway_months: null }), 'Enter month-end cash and spend to see how long the money lasts');
  assert.equal(runwayLine({ cash: 6000, runway_months: 6 }), '6 months at the last 3 months of spend');
  assert.equal(runwayLine({ cash: 6000, runway_months: null }), 'No spend entered yet');
});

const good = { tenant_id: 't', plan_name: 'Pro', currency: 'AED', list_monthly: '1000', monthly: '800', usd_rate: '0.27229', status: 'active', signed_on: '2026-12-01', starts_on: '2026-12-01', ends_on: '', end_reason: '' };

test('a complete signed contract has no problems', () => {
  assert.deepEqual(contractProblems(good), {});
});

test('contract form catches what the database would refuse', () => {
  assert.equal(contractProblems({ ...good, tenant_id: '' }).tenant_id, 'Choose a company.');
  assert.equal(contractProblems({ ...good, currency: 'dirham' }).currency, 'Use the 3-letter code, like AED or USD.');
  assert.equal(contractProblems({ ...good, monthly: '-1' }).monthly, 'Enter 0 or more.');
  assert.equal(contractProblems({ ...good, usd_rate: '0' }).usd_rate, 'Enter how many US dollars one unit is worth, more than 0.');
  assert.equal(contractProblems({ ...good, starts_on: '' }).starts_on, 'A signed contract needs a start date.');
  assert.equal(contractProblems({ ...good, status: 'cancelled', ends_on: '2026-12-05' }).end_reason, 'Say why it ended.');
  assert.equal(contractProblems({ ...good, status: 'cancelled', end_reason: 'Closed' }).ends_on, 'Enter the last day.');
  assert.equal(contractProblems({ ...good, ends_on: '2026-11-01' }).ends_on, 'The end is before the start.');
  // a quote needs no dates
  assert.deepEqual(contractProblems({ ...good, status: 'quote', signed_on: '', starts_on: '' }), {});
});

test('signed contracts can only end by cancelling', () => {
  assert.ok(!allowedStatuses('active').includes('lost'));
  assert.ok(!allowedStatuses('active').includes('quote'));
  assert.deepEqual(allowedStatuses('cancelled'), ['cancelled']);
  assert.ok(!allowedStatuses(null).includes('paused'));
  assert.ok(allowedStatuses('quote').includes('active'));
});
