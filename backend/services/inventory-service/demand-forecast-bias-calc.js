// Forecast bias detection against realized outcomes, not just a backtest. Migration 6230 already stores
// each run's forecast and a backtest-only tracking signal (see demand-forecast-calc.js: trainingSeries
// held out the last few known periods and compared to them). This file instead compares a forecast that
// was made for a future period against the actual that period eventually produced, once real stock
// movements for that period exist. Pure functions, no database.
//
// Classic measures (e.g. Silver/Pyke/Peterson, "Inventory Management and Production Planning and
// Scheduling"):
//   - mean error (bias): mean(actual - forecast). Should sit near zero; a sustained non-zero value
//     means the method is systematically over- or under-forecasting, not just randomly off.
//   - MAPE: mean absolute percentage error, overall accuracy regardless of direction.
//   - tracking signal: running sum of errors divided by the mean absolute deviation (MAD) of those
//     errors. A textbook rule of thumb flags |signal| > 4 as a sustained, non-random bias.

const { accuracy, trackingSignal, BIAS_LIMIT } = require('./demand-forecast-calc');

const round4 = (value) => Math.round(value * 10000) / 10000;
const sum = (values) => values.reduce((total, value) => total + value, 0);
const mean = (values) => (values.length ? sum(values) / values.length : 0);

// One calendar period after `key` for the given forecast period type.
const nextPeriodKey = (key, period) => {
  if (period === 'month') {
    const [year, month] = key.split('-').map(Number);
    const next = new Date(Date.UTC(year, month - 1 + 1, 1));
    return `${next.getUTCFullYear()}-${String(next.getUTCMonth() + 1).padStart(2, '0')}`;
  }
  const DAY_MS = 86400000;
  const next = new Date(`${key}T00:00:00Z`).getTime() + 7 * DAY_MS;
  return new Date(next).toISOString().slice(0, 10);
};

// The last day of a period, so we can tell whether it has finished yet.
const periodEnd = (key, period) => {
  if (period === 'month') {
    const [year, month] = key.split('-').map(Number);
    return new Date(Date.UTC(year, month, 0, 23, 59, 59, 999));
  }
  const DAY_MS = 86400000;
  const start = new Date(`${key}T00:00:00Z`).getTime();
  return new Date(start + 7 * DAY_MS - 1);
};

// Calendar period keys the forecast's horizon steps refer to, derived from the last period of
// history used to make it (forecast[0] is the period right after that one).
const forecastPeriodKeys = (lastHistoryPeriod, period, horizonCount) => {
  const keys = [];
  let cursor = lastHistoryPeriod;
  for (let step = 0; step < horizonCount; step += 1) {
    cursor = nextPeriodKey(cursor, period);
    keys.push(cursor);
  }
  return keys;
};

// Of a forecast's period keys, the ones that have already finished as of `now` -- those are the only
// ones an eventual actual can exist for.
const elapsedCount = (periodKeys, period, now = new Date()) =>
  periodKeys.filter((key) => periodEnd(key, period).getTime() < now.getTime()).length;

const meanError = (actual, predicted) => {
  if (actual.length === 0 || actual.length !== predicted.length) return null;
  return round4(mean(actual.map((value, index) => value - predicted[index])));
};

// Combines mean error, MAPE and tracking signal for one series of forecast/actual pairs, pulled
// together from forecasts made in the past whose periods have since actually happened.
const biasReport = (actual, predicted) => {
  if (!Array.isArray(actual) || !Array.isArray(predicted) || actual.length !== predicted.length) {
    throw new TypeError('Actual and predicted must be equal-length lists');
  }
  if (actual.length === 0) {
    return { periods: 0, mean_error: null, mape: null, tracking_signal: null, mad: null, biased: false, direction: 'none' };
  }
  const acc = accuracy(actual, predicted);
  const signal = trackingSignal(actual, predicted);
  return {
    periods: actual.length,
    mean_error: meanError(actual, predicted),
    mape: acc?.mape ?? null,
    mad: signal.mad,
    tracking_signal: signal.tracking_signal,
    biased: signal.biased,
    direction: signal.direction
  };
};

module.exports = {
  BIAS_LIMIT,
  nextPeriodKey,
  periodEnd,
  forecastPeriodKeys,
  elapsedCount,
  meanError,
  biasReport
};
