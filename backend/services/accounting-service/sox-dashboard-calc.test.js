// Tests for the SOX analytics dashboard aggregation (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const { assertPeriod, buildDashboard } = require('./sox-dashboard-calc');

const PERIOD = { start: '2026-10-01', end: '2026-12-31' };

const control = (overrides = {}) => ({
  id: 'c1',
  code: 'R2R-01',
  name: 'Manual journal entries approved',
  process: 'Record to report',
  control_type: 'preventive',
  frequency: 'monthly',
  owner_role: 'Controller',
  owner_name: null,
  status: 'active',
  created_at: '2026-01-01T00:00:00Z',
  ...overrides,
});

const run = (overrides = {}) => ({
  id: 'r1',
  control_id: 'c1',
  result: 'pass',
  tested_at: '2026-10-15T00:00:00Z',
  ...overrides,
});

test('assertPeriod rejects a bad or reversed period', () => {
  assert.throws(() => assertPeriod({ start: 'nope', end: '2026-12-31' }));
  assert.throws(() => assertPeriod({ start: '2026-12-31', end: '2026-10-01' }));
  assert.doesNotThrow(() => assertPeriod(PERIOD));
});

test('an empty tenant (no controls) returns zeroed totals, not an error', () => {
  const dashboard = buildDashboard({ controls: [], runs: [], period: PERIOD });
  assert.deepEqual(dashboard.totals, {
    totalControls: 0, activeControls: 0, testedThisPeriod: 0, overdueCount: 0,
  });
  assert.deepEqual(dashboard.byCategory, []);
  assert.deepEqual(dashboard.overdueControls, []);
});

test('inactive controls are excluded from active totals and overdue checks', () => {
  const dashboard = buildDashboard({
    controls: [control({ id: 'c1', status: 'active' }), control({ id: 'c2', status: 'inactive', code: 'R2R-02' })],
    runs: [],
    period: PERIOD,
    today: '2026-12-31',
  });
  assert.equal(dashboard.totals.totalControls, 2);
  assert.equal(dashboard.totals.activeControls, 1);
  assert.equal(dashboard.overdueControls.length, 1);
  assert.equal(dashboard.overdueControls[0].code, 'R2R-01');
});

test('a control tested inside the period counts toward testedThisPeriod and is not overdue', () => {
  const dashboard = buildDashboard({
    controls: [control()],
    runs: [run({ tested_at: '2026-11-01T00:00:00Z', result: 'pass' })],
    period: PERIOD,
    today: '2026-11-15', // 14 days after the test, well inside the monthly 45-day threshold
  });
  assert.equal(dashboard.totals.testedThisPeriod, 1);
  assert.equal(dashboard.totals.overdueCount, 0);
  assert.equal(dashboard.passFail.thisPeriod.passRate, 100);
});

test('a monthly control last tested 60 days before "today" is overdue', () => {
  const dashboard = buildDashboard({
    controls: [control()],
    runs: [run({ tested_at: '2026-09-01T00:00:00Z', result: 'pass' })],
    period: PERIOD,
    today: '2026-10-31', // 60 days after 2026-09-01, threshold for monthly is 45
  });
  assert.equal(dashboard.totals.overdueCount, 1);
  assert.equal(dashboard.overdueControls[0].lastTestedAt, '2026-09-01T00:00:00Z');
});

test('a per_event control is overdue only when it has never been tested', () => {
  const neverTested = buildDashboard({
    controls: [control({ frequency: 'per_event', created_at: '2020-01-01T00:00:00Z' })],
    runs: [],
    period: PERIOD,
    today: '2026-12-31',
  });
  assert.equal(neverTested.totals.overdueCount, 1);

  const testedLongAgo = buildDashboard({
    controls: [control({ frequency: 'per_event' })],
    runs: [run({ tested_at: '2020-01-01T00:00:00Z' })],
    period: PERIOD,
    today: '2026-12-31',
  });
  assert.equal(testedLongAgo.totals.overdueCount, 0);
});

test('pass/fail rate uses the latest run per control for current health', () => {
  const dashboard = buildDashboard({
    controls: [control()],
    runs: [
      run({ id: 'r1', tested_at: '2026-10-01T00:00:00Z', result: 'fail' }),
      run({ id: 'r2', tested_at: '2026-11-01T00:00:00Z', result: 'pass' }), // latest, should win
    ],
    period: PERIOD,
    today: '2026-12-31',
  });
  assert.equal(dashboard.passFail.currentHealth.passRate, 100);
  assert.equal(dashboard.passFail.currentHealth.controlsWithAResult, 1);
});

test('byCategory groups by process and reports a pass rate per group', () => {
  const dashboard = buildDashboard({
    controls: [
      control({ id: 'c1', process: 'Record to report' }),
      control({ id: 'c2', process: 'Procure to pay', code: 'P2P-01' }),
    ],
    runs: [
      run({ control_id: 'c1', result: 'pass' }),
      run({ control_id: 'c2', result: 'fail' }),
    ],
    period: PERIOD,
    today: '2026-12-31',
  });
  const byProcess = Object.fromEntries(dashboard.byCategory.map((group) => [group.process, group]));
  assert.equal(byProcess['Record to report'].passRate, 100);
  assert.equal(byProcess['Procure to pay'].passRate, 0);
});

test('byCategory groups a control with no process under "unassigned"', () => {
  const dashboard = buildDashboard({
    controls: [control({ process: null })],
    runs: [],
    period: PERIOD,
    today: '2026-12-31',
  });
  assert.equal(dashboard.byCategory[0].process, 'unassigned');
});

test('trend compares the period to the immediately preceding period of equal length', () => {
  const dashboard = buildDashboard({
    controls: [control()],
    runs: [
      run({ id: 'r1', tested_at: '2026-08-01T00:00:00Z', result: 'fail' }), // previous period
      run({ id: 'r2', tested_at: '2026-11-01T00:00:00Z', result: 'pass' }), // current period
    ],
    period: PERIOD,
    today: '2026-12-31',
  });
  assert.equal(dashboard.trend.currentPeriod.passRate, 100);
  assert.equal(dashboard.trend.previousPeriod.passRate, 0);
  assert.equal(dashboard.trend.direction, 'improving');
});

test('trend reports insufficient_data when one of the two windows has no runs', () => {
  const dashboard = buildDashboard({
    controls: [control()],
    runs: [run({ tested_at: '2026-11-01T00:00:00Z', result: 'pass' })],
    period: PERIOD,
    today: '2026-12-31',
  });
  assert.equal(dashboard.trend.direction, 'insufficient_data');
});

test('the response notes that risk rating is not tracked', () => {
  const dashboard = buildDashboard({ controls: [], runs: [], period: PERIOD });
  assert.ok(dashboard.notes.some((note) => /risk rating/i.test(note)));
});
