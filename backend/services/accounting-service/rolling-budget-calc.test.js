// Run with: node --test rolling-budget-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  toCents,
  addMonths,
  monthsBetween,
  buildRollingForecast,
  varianceFor,
  analyseVariance,
  rankPackages,
} = require('./rolling-budget-calc');

const flat = (months, value) => Object.fromEntries(months.map((m) => [m, value]));
const year = (y) => Array.from({ length: 12 }, (_, i) => `${y}-${String(i + 1).padStart(2, '0')}`);

// ---- Month helpers -----------------------------------------------------------------------------

test('addMonths crosses year ends both ways', () => {
  assert.equal(addMonths('2026-12', 1), '2027-01');
  assert.equal(addMonths('2026-01', -1), '2025-12');
  assert.equal(addMonths('2026-05', -12), '2025-05');
  assert.throws(() => addMonths('2026-13', 1), /YYYY-MM/);
});

test('monthsBetween is inclusive and empty when the end is before the start', () => {
  assert.deepEqual(monthsBetween('2026-11', '2027-02'), ['2026-11', '2026-12', '2027-01', '2027-02']);
  assert.deepEqual(monthsBetween('2026-03', '2026-02'), []);
});

test('toCents avoids float drift', () => {
  assert.equal(toCents(0.1 + 0.2), 30);
  assert.equal(toCents(-2.675), -268);
});

// ---- Rolling forecast ----------------------------------------------------------------------------

test('no actuals yet: every month is open and keep_budget copies the budget', () => {
  const budget = flat(year(2026), 100);
  const result = buildRollingForecast({ startMonth: '2026-01', closedThrough: null, horizonMonths: 12, method: 'keep_budget', budget, actuals: {} });
  assert.equal(result.months.length, 12);
  assert.ok(result.months.every((m) => m.source === 'forecast' && !m.locked && m.amount === 100));
  assert.equal(result.firstOpenMonth, '2026-01');
  assert.equal(result.endMonth, '2026-12');
  assert.equal(result.total, 1200);
});

test('closed months lock to actuals (missing actual = 0) and the horizon extends one month per close', () => {
  const budget = { ...flat(year(2026), 100), ...flat(year(2027), 110) };
  const result = buildRollingForecast({
    startMonth: '2026-01', closedThrough: '2026-03', horizonMonths: 12, method: 'keep_budget',
    budget, actuals: { '2026-01': 90, '2026-03': 120.5 },
  });
  assert.deepEqual(result.months.slice(0, 3).map((m) => [m.month, m.amount, m.source, m.locked]), [
    ['2026-01', 90, 'actual', true], ['2026-02', 0, 'actual', true], ['2026-03', 120.5, 'actual', true],
  ]);
  assert.equal(result.firstOpenMonth, '2026-04');
  assert.equal(result.endMonth, '2027-03');
  assert.equal(result.months.length, 15);
  assert.equal(result.months.filter((m) => !m.locked).length, 12);
  assert.equal(result.months.at(-1).amount, 110);
});

test('all months in the first window closed: the horizon still gives N open months after the close', () => {
  const actuals = flat(year(2026), 50);
  const result = buildRollingForecast({ startMonth: '2026-01', closedThrough: '2026-12', horizonMonths: 12, method: 'run_rate', runRateMonths: 3, budget: {}, actuals });
  assert.equal(result.months.filter((m) => m.locked).length, 12);
  assert.equal(result.months.filter((m) => !m.locked).length, 12);
  assert.equal(result.firstOpenMonth, '2027-01');
  assert.equal(result.endMonth, '2027-12');
  assert.ok(result.months.filter((m) => !m.locked).every((m) => m.amount === 50));
});

test('start month after the close: nothing is locked and the window starts at the start month', () => {
  const result = buildRollingForecast({ startMonth: '2026-06', closedThrough: '2026-02', horizonMonths: 3, method: 'keep_budget', budget: { '2026-06': 5 }, actuals: {} });
  assert.deepEqual(result.months.map((m) => m.month), ['2026-06', '2026-07', '2026-08']);
  assert.ok(result.months.every((m) => !m.locked));
});

test('run_rate averages the last N closed months, using the actuals before the start month too', () => {
  const actuals = { '2025-11': 30, '2025-12': 60, '2026-01': 90 };
  const result = buildRollingForecast({ startMonth: '2026-01', closedThrough: '2026-01', horizonMonths: 2, method: 'run_rate', runRateMonths: 3, budget: {}, actuals });
  assert.deepEqual(result.months.map((m) => m.amount), [90, 60, 60]);
});

test('run_rate keeps a negative average and warns about it', () => {
  const actuals = { '2026-01': -30, '2026-02': -10 };
  const result = buildRollingForecast({ startMonth: '2026-01', closedThrough: '2026-02', horizonMonths: 1, method: 'run_rate', runRateMonths: 2, budget: {}, actuals });
  assert.equal(result.months.at(-1).amount, -20);
  assert.ok(result.warnings.some((w) => /negative/i.test(w)));
});

test('run_rate with no actuals at all falls back to the budget', () => {
  const result = buildRollingForecast({ startMonth: '2026-01', closedThrough: null, horizonMonths: 2, method: 'run_rate', runRateMonths: 3, budget: { '2026-01': 7, '2026-02': 8 }, actuals: {} });
  assert.deepEqual(result.months.map((m) => [m.amount, m.basis]), [[7, 'budget'], [8, 'budget']]);
  assert.ok(result.warnings.some((w) => /budget/i.test(w)));
});

test('prior_year_growth applies the growth % to the same month last year', () => {
  const actuals = { '2025-04': 100, '2025-05': 200 };
  const result = buildRollingForecast({ startMonth: '2026-04', closedThrough: '2026-03', horizonMonths: 2, method: 'prior_year_growth', growthPct: 10, budget: {}, actuals });
  assert.deepEqual(result.months.map((m) => m.amount), [110, 220]);
});

test('prior_year_growth with the prior year missing falls back to the budget for that month only', () => {
  const actuals = { '2025-04': 100 };
  const result = buildRollingForecast({ startMonth: '2026-04', closedThrough: '2026-03', horizonMonths: 2, method: 'prior_year_growth', growthPct: 0, budget: { '2026-05': 75 }, actuals });
  assert.deepEqual(result.months.map((m) => [m.amount, m.basis]), [[100, 'prior_year'], [75, 'budget']]);
});

test('prior_year_growth past 12 months chains onto its own projection', () => {
  const actuals = { '2025-01': 100 };
  const result = buildRollingForecast({ startMonth: '2026-01', closedThrough: '2025-12', horizonMonths: 13, method: 'prior_year_growth', growthPct: 10, budget: {}, actuals });
  assert.equal(result.months[0].amount, 110);
  assert.equal(result.months[12].month, '2027-01');
  assert.equal(result.months[12].amount, 121);
});

test('trend extends a least-squares line through the last N closed months', () => {
  const actuals = { '2026-01': 100, '2026-02': 110, '2026-03': 120 };
  const result = buildRollingForecast({ startMonth: '2026-01', closedThrough: '2026-03', horizonMonths: 2, method: 'trend', trendMonths: 3, budget: {}, actuals });
  assert.deepEqual(result.months.slice(3).map((m) => m.amount), [130, 140]);
});

test('trend with one closed month falls back to run-rate', () => {
  const result = buildRollingForecast({ startMonth: '2026-01', closedThrough: '2026-01', horizonMonths: 1, method: 'trend', trendMonths: 6, budget: {}, actuals: { '2026-01': 40 } });
  assert.deepEqual([result.months[1].amount, result.months[1].basis], [40, 'run_rate']);
});

test('buildRollingForecast rejects bad input', () => {
  assert.throws(() => buildRollingForecast({ startMonth: '2026-01', horizonMonths: 0, method: 'keep_budget' }), /horizon/i);
  assert.throws(() => buildRollingForecast({ startMonth: '2026-01', horizonMonths: 12, method: 'guess' }), /method/i);
  assert.throws(() => buildRollingForecast({ startMonth: '2026-1', horizonMonths: 12, method: 'keep_budget' }), /YYYY-MM/);
});

// ---- Variance -----------------------------------------------------------------------------------

test('revenue above budget is favourable, expense above budget is unfavourable', () => {
  const rev = varianceFor('revenue', 1000, 1200);
  assert.deepEqual([rev.amount, rev.pct, rev.direction], [200, 20, 'favourable']);
  const exp = varianceFor('expense', 1000, 1200);
  assert.deepEqual([exp.amount, exp.pct, exp.direction], [200, 20, 'unfavourable']);
  assert.equal(varianceFor('expense', 1000, 800).direction, 'favourable');
  assert.equal(varianceFor('revenue', 1000, 1000).direction, 'on_budget');
});

test('zero budget gives no % variance and counts as material by % when there is spend', () => {
  const v = varianceFor('expense', 0, 50, { abs: 10, pct: 10, rule: 'both' });
  assert.equal(v.pct, null);
  assert.equal(v.material, true);
  const none = varianceFor('expense', 0, 0, { abs: 10, pct: 10, rule: 'both' });
  assert.deepEqual([none.pct, none.material, none.direction], [null, false, 'on_budget']);
});

test('materiality rule both needs abs AND %, either needs one', () => {
  // 500 over on 100,000 = 0.5 %
  assert.equal(varianceFor('expense', 100000, 100500, { abs: 400, pct: 5, rule: 'both' }).material, false);
  assert.equal(varianceFor('expense', 100000, 100500, { abs: 400, pct: 5, rule: 'either' }).material, true);
  assert.equal(varianceFor('expense', 100, 120, { abs: 0, pct: 20, rule: 'both' }).material, true);
  assert.equal(varianceFor('expense', 100, 120, {}).material, false);
});

test('analyseVariance gives month rows, year-to-date and the full-year outlook per account', () => {
  const result = analyseVariance({
    accounts: [{
      accountId: 'a1', costCenterId: null, type: 'expense',
      budget: { '2026-01': 100, '2026-02': 100, '2026-03': 100 },
      actual: { '2026-01': 90, '2026-02': 150 },
      forecast: { '2026-03': 120 },
    }],
    throughMonth: '2026-02',
    thresholds: { abs: 40, pct: 10, rule: 'both' },
  });
  const [row] = result.accounts;
  assert.equal(row.months.length, 3);
  assert.deepEqual(row.months.map((m) => m.actualVsBudget && m.actualVsBudget.material), [false, true, null]);
  assert.equal(row.months[2].actual, null);
  assert.equal(row.months[2].forecastVsBudget.material, false);
  assert.equal(row.months[2].forecastVsBudget.amount, 20);
  assert.deepEqual([row.ytd.budget, row.ytd.actual, row.ytd.variance.amount], [200, 240, 40]);
  assert.equal(row.ytd.variance.direction, 'unfavourable');
  assert.deepEqual([row.fullYear.budget, row.fullYear.outlook, row.fullYear.variance.amount], [300, 360, 60]);
  assert.equal(result.needsExplanation.length, 3);
});

// ---- Zero-based budgeting ------------------------------------------------------------------------

const pkg = (id, priority, amount, level = 'incremental', lineKey = id) => ({ id, priority, amount, level, lineKey });

test('rankPackages funds in priority order up to the amount, exact fit included', () => {
  const result = rankPackages([pkg('c', 3, 30), pkg('a', 1, 50), pkg('b', 2, 20)], 70);
  assert.deepEqual(result.ranked.map((p) => [p.id, p.funded, p.cumulative]), [['a', true, 50], ['b', true, 70], ['c', false, 100]]);
  assert.deepEqual([result.funded, result.remaining, result.cutoffRank], [70, 0, 2]);
});

test('rankPackages breaks ties: base before incremental, then smaller amount, then id', () => {
  const result = rankPackages([pkg('z', 1, 10), pkg('y', 1, 10), pkg('x', 1, 5), pkg('w', 1, 40, 'base')], 1000);
  assert.deepEqual(result.ranked.map((p) => p.id), ['w', 'x', 'y', 'z']);
});

test('rankPackages stops at the cut-off line unless skipping is allowed', () => {
  const list = [pkg('a', 1, 60), pkg('b', 2, 50), pkg('c', 3, 10)];
  assert.deepEqual(rankPackages(list, 70).ranked.map((p) => p.funded), [true, false, false]);
  const skipping = rankPackages(list, 70, { allowSkip: true });
  assert.deepEqual(skipping.ranked.map((p) => p.funded), [true, false, true]);
  assert.equal(skipping.remaining, 0);
});

test('an incremental package is never funded when its line base package is not', () => {
  const list = [pkg('inc', 1, 10, 'incremental', 'L1'), pkg('base', 2, 100, 'base', 'L1')];
  const result = rankPackages(list, 50, { allowSkip: true });
  const byId = Object.fromEntries(result.ranked.map((p) => [p.id, p]));
  assert.equal(byId.base.funded, false);
  assert.equal(byId.inc.funded, false);
  assert.match(byId.inc.reason, /base/i);
});

test('rankPackages rejects a negative amount to fund and bad packages', () => {
  assert.throws(() => rankPackages([], -1), /amount/i);
  assert.throws(() => rankPackages([pkg('a', 0, 10)], 10), /priority/i);
  assert.throws(() => rankPackages([pkg('a', 1, -10)], 10), /amount/i);
  assert.deepEqual(rankPackages([], 0).ranked, []);
});
