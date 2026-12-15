// Tests for the demand forecast maths. Run: node --test demand-forecast-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  validateSeries,
  movingAverage,
  exponentialSmoothing,
  holt,
  holtWinters,
  accuracy,
  trackingSignal,
  forecastDemand,
  aggregateToPeriods,
  BIAS_LIMIT
} = require('./demand-forecast-calc');

const close = (actual, expected, tolerance = 1e-6) =>
  assert.ok(Math.abs(actual - expected) <= tolerance, `${actual} is not close to ${expected}`);

test('validateSeries rejects negative, non-numeric and non-list input', () => {
  assert.throws(() => validateSeries([1, -2, 3]), TypeError);
  assert.throws(() => validateSeries([1, 'x']), TypeError);
  assert.throws(() => validateSeries([1, Infinity]), TypeError);
  assert.throws(() => validateSeries('1,2'), TypeError);
  assert.deepEqual(validateSeries(['2', 3]), [2, 3]);
});

test('forecastDemand rejects negative history', () => {
  assert.throws(() => forecastDemand([5, 4, -1, 3], { horizon: 2 }), TypeError);
});

test('forecastDemand rejects a bad horizon', () => {
  assert.throws(() => forecastDemand([1, 2, 3], { horizon: 0 }), TypeError);
  assert.throws(() => forecastDemand([1, 2, 3], { horizon: 2.5 }), TypeError);
});

test('empty history gives a zero forecast and no accuracy', () => {
  const result = forecastDemand([], { horizon: 3 });
  assert.equal(result.model, 'none');
  assert.deepEqual(result.forecast, [0, 0, 0]);
  assert.equal(result.accuracy, null);
  assert.equal(result.bias, null);
});

test('one point repeats that point', () => {
  const result = forecastDemand([7], { horizon: 2 });
  assert.equal(result.model, 'moving_average');
  assert.deepEqual(result.forecast, [7, 7]);
  assert.equal(result.accuracy, null);
});

test('two points use their average', () => {
  const result = forecastDemand([4, 6], { horizon: 2 });
  assert.equal(result.model, 'moving_average');
  assert.deepEqual(result.forecast, [5, 5]);
  assert.equal(result.accuracy, null);
});

test('all zeros forecasts zero, MAPE is null, not flagged as biased', () => {
  const result = forecastDemand(new Array(12).fill(0), { horizon: 3 });
  assert.deepEqual(result.forecast, [0, 0, 0]);
  assert.equal(result.accuracy.mae, 0);
  assert.equal(result.accuracy.mape, null);
  assert.equal(result.bias.tracking_signal, 0);
  assert.equal(result.bias.biased, false);
});

test('constant series forecasts the constant with zero error', () => {
  const result = forecastDemand(new Array(10).fill(25), { horizon: 4 });
  assert.deepEqual(result.forecast, [25, 25, 25, 25]);
  assert.equal(result.accuracy.mae, 0);
  assert.equal(result.accuracy.mape, 0);
  assert.equal(result.bias.biased, false);
});

test('clear trend picks Holt and keeps climbing', () => {
  const series = Array.from({ length: 16 }, (_, index) => 10 + 5 * index);
  const result = forecastDemand(series, { horizon: 3 });
  assert.equal(result.model, 'holt');
  close(result.forecast[0], 90, 1);
  close(result.forecast[2], 100, 1.5);
  assert.ok(result.accuracy.mae < 1);
});

test('clear seasonality with enough seasons picks Holt-Winters', () => {
  const pattern = [10, 30, 50, 20];
  const series = Array.from({ length: 16 }, (_, index) => pattern[index % 4] + index * 0.5);
  const result = forecastDemand(series, { horizon: 4, seasonLength: 4 });
  assert.equal(result.model, 'holt_winters');
  assert.ok(result.forecast[2] > result.forecast[0], 'peak season stays above the low season');
  assert.ok(result.accuracy.mae < 3);
});

test('Holt-Winters is not tried with less than two seasons of training data', () => {
  const pattern = [10, 30, 50, 20];
  const series = Array.from({ length: 7 }, (_, index) => pattern[index % 4]);
  const result = forecastDemand(series, { horizon: 2, seasonLength: 4 });
  assert.ok(!result.candidates.some((candidate) => candidate.model === 'holt_winters'));
});

test('the same input always gives the same answer', () => {
  const series = [12, 15, 11, 18, 20, 17, 22, 25, 21, 27, 30, 26];
  assert.deepEqual(forecastDemand(series, { horizon: 3 }), forecastDemand(series, { horizon: 3 }));
});

test('forecasts are never negative', () => {
  const series = [100, 80, 60, 40, 20, 5, 1, 0];
  const result = forecastDemand(series, { horizon: 6 });
  assert.ok(result.forecast.every((value) => value >= 0));
});

test('movingAverage forecasts the mean of the last window', () => {
  const { forecast, fitted } = movingAverage([2, 4, 6, 8], { window: 2, horizon: 2 });
  assert.deepEqual(forecast, [7, 7]);
  assert.deepEqual(fitted, [null, null, 3, 5]);
});

test('exponentialSmoothing with alpha 1 follows the last value', () => {
  const { forecast } = exponentialSmoothing([3, 9, 4], { alpha: 1, horizon: 2 });
  assert.deepEqual(forecast, [4, 4]);
});

test('holt extrapolates a straight line exactly', () => {
  const { forecast } = holt([2, 4, 6, 8, 10], { alpha: 0.5, beta: 0.5, horizon: 2 });
  close(forecast[0], 12);
  close(forecast[1], 14);
});

test('holtWinters needs two full seasons', () => {
  assert.throws(() => holtWinters([1, 2, 3, 4, 5], { alpha: 0.5, beta: 0.1, gamma: 0.1, seasonLength: 4, horizon: 1 }), TypeError);
});

test('accuracy guards MAPE against zero actuals', () => {
  const result = accuracy([0, 10, 20], [5, 12, 18]);
  close(result.mae, 3);
  close(result.mape, 15);
  assert.equal(accuracy([0, 0], [1, 1]).mape, null);
});

test('trackingSignal flags steady under-forecasting', () => {
  const actual = [12, 13, 12, 14, 13, 12, 14, 13];
  const predicted = new Array(8).fill(10);
  const bias = trackingSignal(actual, predicted);
  assert.ok(bias.tracking_signal > BIAS_LIMIT);
  assert.equal(bias.biased, true);
  assert.equal(bias.direction, 'under_forecast');
});

test('trackingSignal does not flag errors that cancel out', () => {
  const bias = trackingSignal([12, 8, 12, 8, 12, 8], new Array(6).fill(10));
  assert.equal(bias.biased, false);
  assert.equal(bias.direction, 'none');
});

test('trackingSignal flags steady over-forecasting', () => {
  const bias = trackingSignal([5, 6, 5, 6, 5, 6], new Array(6).fill(10));
  assert.equal(bias.biased, true);
  assert.equal(bias.direction, 'over_forecast');
});

test('aggregateToPeriods sums demand per month and fills empty months', () => {
  const result = aggregateToPeriods([
    { date: '2026-01-05', quantity: 3 },
    { date: '2026-01-20', quantity: 2 },
    { date: '2026-03-01', quantity: 4 }
  ], { period: 'month', from: '2026-01-01', to: '2026-03-31' });
  assert.deepEqual(result.periods, ['2026-01', '2026-02', '2026-03']);
  assert.deepEqual(result.series, [5, 0, 4]);
});

test('aggregateToPeriods groups weeks from Monday', () => {
  const result = aggregateToPeriods([
    { date: '2026-12-07', quantity: 1 },
    { date: '2026-12-13', quantity: 2 },
    { date: '2026-12-14', quantity: 5 }
  ], { period: 'week', from: '2026-12-07', to: '2026-12-14' });
  assert.deepEqual(result.periods, ['2026-12-07', '2026-12-14']);
  assert.deepEqual(result.series, [3, 5]);
});

test('aggregateToPeriods ignores rows outside the range and rejects bad periods', () => {
  const result = aggregateToPeriods([{ date: '2025-12-31', quantity: 9 }], { period: 'month', from: '2026-01-01', to: '2026-01-31' });
  assert.deepEqual(result.series, [0]);
  assert.throws(() => aggregateToPeriods([], { period: 'day', from: '2026-01-01', to: '2026-01-31' }), TypeError);
});
