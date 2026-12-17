// Tests for the collaborative S&OP maths. Run: node --test sop-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  ROLES,
  parsePeriodMonth,
  validateRole,
  validateQty,
  validateNote,
  varianceVsBaseline,
  summarizeCycle
} = require('./sop-calc');

test('parsePeriodMonth accepts YYYY-MM and returns the first of month', () => {
  assert.equal(parsePeriodMonth('2026-01'), '2026-01-01');
  assert.equal(parsePeriodMonth('2026-12'), '2026-12-01');
});

test('parsePeriodMonth rejects bad months and formats', () => {
  assert.throws(() => parsePeriodMonth('2026-13'), TypeError);
  assert.throws(() => parsePeriodMonth('2026-00'), TypeError);
  assert.throws(() => parsePeriodMonth('2026/01'), TypeError);
  assert.throws(() => parsePeriodMonth('2026-1'), TypeError);
  assert.throws(() => parsePeriodMonth(''), TypeError);
  assert.throws(() => parsePeriodMonth(null), TypeError);
});

test('validateRole only accepts the three stakeholders', () => {
  assert.equal(validateRole('demand_planner'), 'demand_planner');
  assert.equal(validateRole('supply_planner'), 'supply_planner');
  assert.equal(validateRole('finance'), 'finance');
  assert.throws(() => validateRole('owner'), TypeError);
  assert.throws(() => validateRole(''), TypeError);
});

test('validateQty rejects negative and non-numeric values, rounds to 2dp', () => {
  assert.equal(validateQty('120.456'), 120.46);
  assert.equal(validateQty(0), 0);
  assert.throws(() => validateQty(-1), TypeError);
  assert.throws(() => validateQty('abc'), TypeError);
  assert.throws(() => validateQty(Infinity), TypeError);
});

test('validateNote trims, allows blank, rejects too long', () => {
  assert.equal(validateNote('  trade show bump  '), 'trade show bump');
  assert.equal(validateNote(''), null);
  assert.equal(validateNote(null), null);
  assert.throws(() => validateNote('x'.repeat(1001)), TypeError);
});

test('varianceVsBaseline is null with no or zero baseline', () => {
  assert.equal(varianceVsBaseline(100, null), null);
  assert.equal(varianceVsBaseline(100, 0), null);
});

test('varianceVsBaseline is a signed percentage', () => {
  assert.equal(varianceVsBaseline(120, 100), 20);
  assert.equal(varianceVsBaseline(80, 100), -20);
});

test('summarizeCycle with no proposals is not ready and has no average', () => {
  const summary = summarizeCycle({ proposals: [], baselineQty: 100 });
  assert.equal(summary.ready_for_consensus, false);
  assert.equal(summary.suggested_average, null);
  assert.equal(summary.spread, null);
  assert.deepEqual(ROLES.map((role) => summary.latest_by_role[role]), [null, null, null]);
});

test('summarizeCycle takes the latest proposal per role and averages across roles', () => {
  const proposals = [
    { role: 'demand_planner', proposed_qty: 100, note: 'first pass', created_at: '2026-01-01T00:00:00Z' },
    { role: 'demand_planner', proposed_qty: 110, note: 'trade show bump', created_at: '2026-01-02T00:00:00Z' },
    { role: 'supply_planner', proposed_qty: 90, note: 'capacity cap', created_at: '2026-01-01T12:00:00Z' },
    { role: 'finance', proposed_qty: 95, note: null, created_at: '2026-01-01T06:00:00Z' }
  ];
  const summary = summarizeCycle({ proposals, baselineQty: 100 });
  assert.equal(summary.ready_for_consensus, true);
  assert.equal(summary.latest_by_role.demand_planner.proposed_qty, 110);
  assert.equal(summary.latest_by_role.demand_planner.note, 'trade show bump');
  assert.equal(summary.latest_by_role.demand_planner.variance_vs_baseline_pct, 10);
  assert.equal(summary.suggested_average, 98.33);
  assert.equal(summary.spread, 20);
});

test('summarizeCycle ignores proposals with an unknown role', () => {
  const proposals = [{ role: 'ceo', proposed_qty: 500, created_at: '2026-01-01T00:00:00Z' }];
  const summary = summarizeCycle({ proposals, baselineQty: null });
  assert.equal(summary.ready_for_consensus, false);
  assert.equal(summary.baseline_qty, null);
});
