// Run with: node --test revenue-forecast-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  runRateBaseline,
  collectionProbability,
  projectCollections,
  buildRevenueForecast,
} = require('./revenue-forecast-calc');

const flat = (months, value) => Object.fromEntries(months.map((m) => [m, value]));

// ---- runRateBaseline -------------------------------------------------------------------------------

test('runRateBaseline averages the look-back window, missing months counted as 0', () => {
  const warnings = [];
  const baseline = runRateBaseline({ '2026-01': 100, '2026-02': 200, '2026-03': 300 }, '2026-03', 3, warnings);
  assert.equal(baseline, 200);
  assert.deepEqual(warnings, []);
});

test('runRateBaseline warns and treats a gap as 0', () => {
  const warnings = [];
  const baseline = runRateBaseline({ '2026-03': 300 }, '2026-03', 3, warnings);
  assert.equal(baseline, 100);
  assert.ok(warnings[0].includes('no revenue booked'));
});

test('runRateBaseline with nothing at all warns and returns 0', () => {
  const warnings = [];
  assert.equal(runRateBaseline({}, '2026-03', 3, warnings), 0);
  assert.ok(warnings[0].includes('look-back window'));
});

// ---- collectionProbability --------------------------------------------------------------------------

test('collectionProbability falls as an invoice gets later, mirroring the collections queue risk bands', () => {
  assert.equal(collectionProbability(10, null), 0.9);
  assert.equal(collectionProbability(45, null), 0.75);
  assert.equal(collectionProbability(70, null), 0.5);
  assert.equal(collectionProbability(200, null), 0);
});

test('collectionProbability for a not-yet-due invoice uses the credit score', () => {
  assert.equal(collectionProbability(0, 100), 0.95);
  assert.equal(collectionProbability(-5, 0), 0.8);
  assert.equal(collectionProbability(0, null), 0.9);
});

// ---- projectCollections -----------------------------------------------------------------------------

test('projectCollections pulls an already-overdue invoice into the first forecast month', () => {
  const warnings = [];
  const result = projectCollections(
    [{ id: 'a', balance: 1000, dueDate: '2025-11-01', score: 90 }],
    Date.parse('2026-01-15') / 86400000, '2026-02', '2026-04', warnings,
  );
  assert.ok(result['2026-02']);
  assert.equal(result['2026-02'].balance, 1000);
});

test('projectCollections keeps a not-yet-due invoice in its own due month', () => {
  const warnings = [];
  const result = projectCollections(
    [{ id: 'a', balance: 500, dueDate: '2026-03-10', score: null }],
    Date.parse('2026-01-15') / 86400000, '2026-02', '2026-04', warnings,
  );
  assert.ok(result['2026-03']);
  assert.equal(result['2026-03'].expected, 450);
});

test('projectCollections drops and warns about invoices due past the horizon', () => {
  const warnings = [];
  const result = projectCollections(
    [{ id: 'a', balance: 500, dueDate: '2027-01-10', score: null }],
    Date.parse('2026-01-15') / 86400000, '2026-02', '2026-04', warnings,
  );
  assert.deepEqual(result, {});
  assert.ok(warnings[0].includes('after the forecast horizon'));
});

test('projectCollections rejects an invoice with no positive balance', () => {
  assert.throws(() => projectCollections(
    [{ id: 'a', balance: 0, dueDate: '2026-03-10' }],
    Date.parse('2026-01-15') / 86400000, '2026-02', '2026-04', [],
  ), /balance must be greater than 0/);
});

// ---- buildRevenueForecast ---------------------------------------------------------------------------

test('blends scheduled and run-rate revenue, flat growth', () => {
  const result = buildRevenueForecast({
    asOfMonth: '2026-01', asOf: '2026-01-31', horizonMonths: 3, runRateMonths: 3, growthPct: 0,
    historicalRevenue: flat(['2025-11', '2025-12', '2026-01'], 1000),
    scheduledRevenue: { '2026-02': 400 },
    openInvoices: [],
  });
  assert.equal(result.runRateBaseline, 1000);
  assert.deepEqual(result.months.map((m) => m.month), ['2026-02', '2026-03', '2026-04']);
  assert.equal(result.months[0].scheduledAmount, 400);
  assert.equal(result.months[0].runRateAmount, 1000);
  assert.equal(result.months[0].forecastAmount, 1400);
  assert.equal(result.months[1].scheduledAmount, 0);
  assert.equal(result.months[1].forecastAmount, 1000);
  assert.equal(result.totals.forecastAmount, 1400 + 1000 + 1000);
});

test('positive growthPct compounds forward month by month', () => {
  const result = buildRevenueForecast({
    asOfMonth: '2026-01', asOf: '2026-01-31', horizonMonths: 12, runRateMonths: 1, growthPct: 12,
    historicalRevenue: { '2026-01': 1000 }, scheduledRevenue: {}, openInvoices: [],
  });
  // One month ahead already carries a sliver of growth; growth compounds further out
  assert.equal(result.months[0].runRateAmount, 1009.49);
  assert.ok(result.months.at(-1).runRateAmount > result.months[0].runRateAmount);
});

test('warns when there is no scheduled revenue at all', () => {
  const result = buildRevenueForecast({
    asOfMonth: '2026-01', asOf: '2026-01-31', horizonMonths: 1, runRateMonths: 1, growthPct: 0,
    historicalRevenue: { '2026-01': 500 }, scheduledRevenue: {}, openInvoices: [],
  });
  assert.ok(result.warnings.some((w) => w.includes('run-rate only')));
});

test('end to end: blends scheduled, run-rate and weighted collections together', () => {
  const result = buildRevenueForecast({
    asOfMonth: '2026-01', asOf: '2026-01-20', horizonMonths: 2, runRateMonths: 2, growthPct: 0,
    historicalRevenue: { '2025-12': 2000, '2026-01': 2000 },
    scheduledRevenue: { '2026-02': 500 },
    openInvoices: [
      { id: 'overdue', balance: 1000, dueDate: '2025-12-01', score: null }, // overdue 50 days -> factor 0.5 risk -> 0.5 collected
      { id: 'upcoming', balance: 300, dueDate: '2026-02-15', score: 100 }, // not yet due, perfect score
    ],
  });
  assert.equal(result.months[0].month, '2026-02');
  assert.equal(result.months[0].scheduledAmount, 500);
  assert.equal(result.months[0].runRateAmount, 2000);
  assert.equal(result.months[0].forecastAmount, 2500);
  // overdue invoice pulled into first month (50 days late -> 25% at-risk share -> 75% collected),
  // upcoming invoice stays in its own due month (same month here, perfect score -> 95% collected)
  assert.equal(result.months[0].openBalanceDue, 1300);
  assert.equal(result.months[0].projectedCollections, 750 + 285);
  assert.equal(result.months[1].openBalanceDue, 0);
});

test('rejects a bad horizon or an unparseable as_of', () => {
  assert.throws(() => buildRevenueForecast({ asOfMonth: '2026-01', asOf: '2026-01-01', horizonMonths: 0 }), /horizon/);
  assert.throws(() => buildRevenueForecast({ asOfMonth: '2026-01', asOf: 'not-a-date' }), /as_of/);
  assert.throws(() => buildRevenueForecast({ asOfMonth: 'bad', asOf: '2026-01-01' }), /YYYY-MM/);
});
