// Tests for forecast bias detection against realized actuals. Run: node --test demand-forecast-bias-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  nextPeriodKey,
  periodEnd,
  forecastPeriodKeys,
  elapsedCount,
  meanError,
  biasReport,
  BIAS_LIMIT
} = require('./demand-forecast-bias-calc');

const close = (actual, expected, tolerance = 1e-3) =>
  assert.ok(Math.abs(actual - expected) <= tolerance, `${actual} is not close to ${expected}`);

test('nextPeriodKey steps one month, rolling the year over', () => {
  assert.equal(nextPeriodKey('2026-10', 'month'), '2026-11');
  assert.equal(nextPeriodKey('2026-12', 'month'), '2027-01');
});

test('nextPeriodKey steps one week', () => {
  assert.equal(nextPeriodKey('2026-12-07', 'week'), '2026-12-14');
});

test('forecastPeriodKeys continues straight after the last history period', () => {
  assert.deepEqual(forecastPeriodKeys('2026-10', 'month', 3), ['2026-11', '2026-12', '2027-01']);
  assert.deepEqual(forecastPeriodKeys('2026-12-07', 'week', 2), ['2026-12-14', '2026-12-21']);
});

test('periodEnd gives the last instant of a month, leap year included', () => {
  assert.equal(periodEnd('2024-02', 'month').toISOString(), '2024-02-29T23:59:59.999Z');
  assert.equal(periodEnd('2026-11', 'month').toISOString(), '2026-11-30T23:59:59.999Z');
});

test('periodEnd gives the last instant of a week starting on the given Monday', () => {
  assert.equal(periodEnd('2026-12-07', 'week').toISOString(), '2026-12-13T23:59:59.999Z');
});

test('elapsedCount only counts periods that have fully finished', () => {
  const now = new Date('2026-12-17T12:00:00Z');
  const keys = forecastPeriodKeys('2026-10', 'month', 3); // ['2026-11', '2026-12', '2027-01']
  // November is over; December (this month) and January are not.
  assert.equal(elapsedCount(keys, 'month', now), 1);
});

test('meanError is null on mismatched or empty input', () => {
  assert.equal(meanError([], []), null);
  assert.equal(meanError([1, 2], [1]), null);
});

test('meanError is the signed average of actual minus forecast', () => {
  assert.equal(meanError([110, 90], [100, 100]), 0);
  assert.equal(meanError([10, 20, 15, 25, 30], [0, 0, 0, 0, 0]), 20);
});

test('biasReport rejects mismatched lengths', () => {
  assert.throws(() => biasReport([1, 2], [1]), TypeError);
});

test('biasReport on empty input reports nothing, not biased', () => {
  const report = biasReport([], []);
  assert.equal(report.periods, 0);
  assert.equal(report.mean_error, null);
  assert.equal(report.biased, false);
  assert.equal(report.direction, 'none');
});

// Textbook sustained under-forecast: a flat forecast of 100 that actual demand keeps beating.
// errors = [10, 20, 15, 25, 30], cumulative = 100, MAD = 20, tracking signal = 100 / 20 = 5
test('sustained under-forecast is flagged with a positive tracking signal over the limit', () => {
  const actual = [110, 120, 115, 125, 130];
  const predicted = [100, 100, 100, 100, 100];
  const report = biasReport(actual, predicted);
  assert.equal(report.periods, 5);
  assert.equal(report.mean_error, 20);
  assert.equal(report.tracking_signal, 5);
  assert.ok(Math.abs(report.tracking_signal) > BIAS_LIMIT);
  assert.equal(report.biased, true);
  assert.equal(report.direction, 'under_forecast');
  close(report.mape, 16.3754);
});

// Mirror case: forecast consistently too high.
test('sustained over-forecast is flagged with a negative tracking signal over the limit', () => {
  const actual = [90, 80, 85, 75, 70];
  const predicted = [100, 100, 100, 100, 100];
  const report = biasReport(actual, predicted);
  assert.equal(report.mean_error, -20);
  assert.equal(report.tracking_signal, -5);
  assert.equal(report.biased, true);
  assert.equal(report.direction, 'over_forecast');
});

// Errors alternate sign and cancel out: unbiased, even though no single period is exact.
test('alternating errors cancel out and are not flagged as biased', () => {
  const actual = [100, 100, 100, 100];
  const predicted = [105, 95, 105, 95];
  const report = biasReport(actual, predicted);
  assert.equal(report.mean_error, 0);
  assert.equal(report.tracking_signal, 0);
  assert.equal(report.biased, false);
  assert.equal(report.direction, 'none');
});

// A small, real-world error (just under the textbook limit of 4) is not flagged.
test('a mild, not-yet-sustained bias stays under the limit', () => {
  // errors = [5, 6, 4, 5], cumulative = 20, MAD = 5, tracking signal = 4 exactly: not > 4
  const actual = [105, 106, 104, 105];
  const predicted = [100, 100, 100, 100];
  const report = biasReport(actual, predicted);
  assert.equal(report.tracking_signal, 4);
  assert.equal(report.biased, false);
  assert.equal(report.direction, 'none');
});
