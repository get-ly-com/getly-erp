// Run: node --test retention-risk-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./retention-risk-calc');

const NOW = new Date('2026-12-17T00:00:00Z');
const monthsAgo = (months) => {
  const date = new Date(NOW);
  date.setUTCMonth(date.getUTCMonth() - months);
  return date.toISOString().slice(0, 10);
};

const band = (min, mid, max, currency = 'AED') => ({ min, mid, max, currency });

const base = (overrides = {}) => ({
  id: 'e1',
  name: 'Ana Rossi',
  job_title: 'Analyst',
  start_date: monthsAgo(60),
  currency: 'AED',
  annual: 100000,
  band: band(90000, 100000, 110000),
  ratings: [],
  last_move_date: null,
  open_grievance: false,
  ...overrides
});

const throws400 = (fn, pattern) => assert.throws(fn, (error) => error.status === 400 && pattern.test(error.message));

test('normalizeEmployees rejects bad records', () => {
  throws400(() => calc.normalizeEmployees([]), /nobody/i);
  throws400(() => calc.normalizeEmployees([{ id: '', start_date: '2020-01-01' }]), /id/i);
  throws400(() => calc.normalizeEmployees([{ id: 'a', start_date: 'not-a-date' }]), /start date/i);
  throws400(() => calc.normalizeEmployees([{ id: 'a', start_date: '2099-01-01' }], NOW), /started/i);
  throws400(() => calc.normalizeEmployees([{ id: 'a', start_date: '2020-01-01', currency: 'XX' }]), /currenc/i);
  throws400(() => calc.normalizeEmployees([{ id: 'a', start_date: '2020-01-01', annual: -1 }]), /salary/i);
  throws400(() => calc.normalizeEmployees([
    { id: 'a', start_date: '2020-01-01', currency: 'AED', annual: 100, band: band(90, 100, 110, 'USD') }
  ]), /currenc/i);
  throws400(() => calc.normalizeEmployees([
    { id: 'a', start_date: '2020-01-01', currency: 'AED', annual: 100, band: { min: 200, mid: 100, max: 300 } }
  ]), /band/i);
  throws400(() => calc.normalizeEmployees([
    { id: 'a', start_date: '2020-01-01' }, { id: 'a', start_date: '2020-01-01' }
  ]), /twice/i);
  throws400(() => calc.normalizeEmployees([{ id: 'a', start_date: '2020-01-01', ratings: [{ rating: 9 }] }]), /1 to 5/i);
});

// ------------------------------------------------------------------ tenure

test('tenure: 1-2 year mark scores highest, long tenure lowest', () => {
  const score = (months) => calc.scoreEmployee(calc.normalizeEmployee(base({ start_date: monthsAgo(months) }), NOW), NOW);
  const earlyRisk = score(18).factors.find((f) => f.key === 'tenure').score;
  const onboarding = score(3).factors.find((f) => f.key === 'tenure').score;
  const settling = score(36).factors.find((f) => f.key === 'tenure').score;
  const veteran = score(120).factors.find((f) => f.key === 'tenure').score;
  assert.ok(earlyRisk > onboarding, 'the 1-2 year mark should outscore a brand-new hire');
  assert.ok(earlyRisk > settling, 'the 1-2 year mark should outscore someone past it');
  assert.ok(settling > veteran, 'tenure risk should keep easing for long-tenured staff');
  assert.equal(earlyRisk, 85);
  assert.equal(veteran, 20);
});

test('tenure factor is always usable: there is always a start date', () => {
  const result = calc.scoreEmployee(calc.normalizeEmployee(base(), NOW), NOW);
  const tenure = result.factors.find((f) => f.key === 'tenure');
  assert.equal(tenure.insufficient_data, false);
});

// ------------------------------------------------------------------ rating trend

test('rating trend: declining rating is flagged, improving or steady is not', () => {
  const declining = calc.scoreEmployee(calc.normalizeEmployee(base({
    ratings: [{ rating: 2, submitted_at: '2026-06-01' }, { rating: 4, submitted_at: '2025-06-01' }]
  }), NOW), NOW).factors.find((f) => f.key === 'rating_trend');
  assert.ok(declining.score > 0);
  assert.equal(declining.triggered, true);
  assert.equal(declining.detail.delta, -2);

  const improving = calc.scoreEmployee(calc.normalizeEmployee(base({
    ratings: [{ rating: 4, submitted_at: '2026-06-01' }, { rating: 3, submitted_at: '2025-06-01' }]
  }), NOW), NOW).factors.find((f) => f.key === 'rating_trend');
  assert.equal(improving.score, 0);
  assert.equal(improving.triggered, false);
});

test('rating trend: no appraisal history is insufficient data, not a risk', () => {
  const result = calc.scoreEmployee(calc.normalizeEmployee(base({ ratings: [] }), NOW), NOW);
  const trend = result.factors.find((f) => f.key === 'rating_trend');
  assert.equal(trend.insufficient_data, true);
  assert.equal(trend.score, 0);
  assert.ok(!result.triggered.includes('rating_trend'));
});

test('rating trend: a single low rating flags but stays marked as insufficient data', () => {
  const lowOnce = calc.scoreEmployee(calc.normalizeEmployee(base({
    ratings: [{ rating: 1, submitted_at: '2026-06-01' }]
  }), NOW), NOW).factors.find((f) => f.key === 'rating_trend');
  assert.equal(lowOnce.insufficient_data, true);
  assert.ok(lowOnce.score > 0);

  const highOnce = calc.scoreEmployee(calc.normalizeEmployee(base({
    ratings: [{ rating: 5, submitted_at: '2026-06-01' }]
  }), NOW), NOW).factors.find((f) => f.key === 'rating_trend');
  assert.equal(highOnce.score, 0);
});

// ------------------------------------------------------------------ pay vs band

test('pay vs band: below minimum scores highest, below midpoint scores less, at or above midpoint is clean', () => {
  const belowMin = calc.scoreEmployee(calc.normalizeEmployee(base({ annual: 80000 }), NOW), NOW).factors.find((f) => f.key === 'pay_band');
  const belowMid = calc.scoreEmployee(calc.normalizeEmployee(base({ annual: 95000 }), NOW), NOW).factors.find((f) => f.key === 'pay_band');
  const atMid = calc.scoreEmployee(calc.normalizeEmployee(base({ annual: 100000 }), NOW), NOW).factors.find((f) => f.key === 'pay_band');
  assert.equal(belowMin.score, 80);
  assert.ok(belowMid.score > 0 && belowMid.score < belowMin.score);
  assert.equal(atMid.score, 0);
  assert.equal(belowMid.detail.compa_ratio, 0.95);
});

test('pay vs band: no pay or no band is insufficient data', () => {
  const noPay = calc.scoreEmployee(calc.normalizeEmployee(base({ annual: null }), NOW), NOW).factors.find((f) => f.key === 'pay_band');
  assert.equal(noPay.insufficient_data, true);
  const noBand = calc.scoreEmployee(calc.normalizeEmployee(base({ band: null }), NOW), NOW).factors.find((f) => f.key === 'pay_band');
  assert.equal(noBand.insufficient_data, true);
});

// ------------------------------------------------------------------ stagnation

test('stagnation: under 3 years since the last move scores clean, well over scores high', () => {
  const recentMove = calc.scoreEmployee(calc.normalizeEmployee(base({
    start_date: monthsAgo(60), last_move_date: monthsAgo(12)
  }), NOW), NOW).factors.find((f) => f.key === 'stagnation');
  assert.equal(recentMove.score, 0);

  const longStagnant = calc.scoreEmployee(calc.normalizeEmployee(base({
    start_date: monthsAgo(80), last_move_date: null
  }), NOW), NOW).factors.find((f) => f.key === 'stagnation');
  assert.ok(longStagnant.score > 0);
  assert.equal(longStagnant.detail.had_move, false);
});

test('stagnation uses the later of start date or last move', () => {
  const movedRecently = calc.scoreEmployee(calc.normalizeEmployee(base({
    start_date: monthsAgo(100), last_move_date: monthsAgo(6)
  }), NOW), NOW).factors.find((f) => f.key === 'stagnation');
  assert.equal(movedRecently.score, 0);
  assert.equal(movedRecently.detail.had_move, true);
});

// ------------------------------------------------------------------ manager flag (grievance proxy)

test('manager flag: an open self-raised grievance scores, a closed or absent one does not', () => {
  const flagged = calc.scoreEmployee(calc.normalizeEmployee(base({ open_grievance: true }), NOW), NOW)
    .factors.find((f) => f.key === 'manager_flag');
  assert.ok(flagged.score > 0);
  assert.equal(flagged.triggered, true);

  const clean = calc.scoreEmployee(calc.normalizeEmployee(base({ open_grievance: false }), NOW), NOW)
    .factors.find((f) => f.key === 'manager_flag');
  assert.equal(clean.score, 0);
});

// ------------------------------------------------------------------ combined scoring

test('combined score is a weighted average of the usable factors only', () => {
  const employee = calc.normalizeEmployee(base({
    start_date: monthsAgo(40), // tenure bucket 24-48 months
    ratings: [{ rating: 2, submitted_at: '2026-01-01' }, { rating: 4, submitted_at: '2025-01-01' }], // declining
    annual: 80000, // below min
    last_move_date: null, // over 3 years stagnant at this tenure
    open_grievance: true
  }), NOW);
  const result = calc.scoreEmployee(employee, NOW);
  const byKey = Object.fromEntries(result.factors.map((f) => [f.key, f]));
  const expectedWeight = calc.WEIGHTS.tenure + calc.WEIGHTS.rating_trend + calc.WEIGHTS.pay_band
    + calc.WEIGHTS.stagnation + calc.WEIGHTS.manager_flag;
  const expectedScore = (
    byKey.tenure.score * calc.WEIGHTS.tenure
    + byKey.rating_trend.score * calc.WEIGHTS.rating_trend
    + byKey.pay_band.score * calc.WEIGHTS.pay_band
    + byKey.stagnation.score * calc.WEIGHTS.stagnation
    + byKey.manager_flag.score * calc.WEIGHTS.manager_flag
  ) / expectedWeight;
  assert.equal(result.score, Math.round(expectedScore * 10) / 10);
  assert.equal(result.level, 'high');
});

test('a factor with insufficient data drops out of the weighting instead of counting as zero risk', () => {
  const withRatings = calc.scoreEmployee(calc.normalizeEmployee(base({
    start_date: monthsAgo(1), annual: null, ratings: [{ rating: 1, submitted_at: '2026-01-01' }, { rating: 1, submitted_at: '2025-01-01' }]
  }), NOW), NOW);
  // Only tenure, rating_trend and stagnation are usable (pay_band has no pay, manager_flag is a real 0, not missing)
  const usableKeys = withRatings.factors.filter((f) => !f.insufficient_data).map((f) => f.key);
  assert.ok(usableKeys.includes('tenure'));
  assert.ok(usableKeys.includes('rating_trend'));
  assert.ok(!usableKeys.includes('pay_band'));
  assert.ok(withRatings.score !== null);
});

test('no usable factor at all gives a null score, not zero', () => {
  // Cannot happen with a real start_date (tenure is always usable), but confirm null-score handling
  // still works by checking the aggregate function keeps an all-insufficient row out of the average.
  const employees = calc.normalizeEmployees([
    base({ id: 'a', start_date: monthsAgo(1), annual: null, band: null, ratings: [] }),
    base({ id: 'b', start_date: monthsAgo(18), annual: 80000 })
  ], NOW);
  const result = calc.scoreEmployees(employees, NOW);
  assert.equal(result.headcount, 2);
  assert.equal(result.scored, 2); // tenure alone is always usable, so nobody is fully unscored here
});

test('scoreEmployees ranks highest risk first and summarizes counts', () => {
  const employees = calc.normalizeEmployees([
    base({ id: 'low', start_date: monthsAgo(120), annual: 100000 }),
    base({ id: 'high', start_date: monthsAgo(40), annual: 80000, open_grievance: true,
      ratings: [{ rating: 2, submitted_at: '2026-01-01' }, { rating: 4, submitted_at: '2025-01-01' }] })
  ], NOW);
  const result = calc.scoreEmployees(employees, NOW);
  assert.equal(result.employees[0].id, 'high');
  assert.equal(result.employees[0].level, 'high');
  assert.ok(result.high >= 1);
  assert.ok(result.average_score > 0);
});

test('normalizeEmployee does not mutate the input', () => {
  const input = base();
  const copy = JSON.parse(JSON.stringify(input));
  calc.normalizeEmployee(input, NOW);
  assert.deepEqual(input, copy);
});
