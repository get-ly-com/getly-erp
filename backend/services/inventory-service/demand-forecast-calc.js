// Demand forecast maths. Pure functions, no database, no randomness: the same history always gives the same answer.
// Models: simple moving average, single exponential smoothing, Holt (trend) and Holt-Winters additive (season).
// The model is picked by the lowest mean absolute error (MAE) on the last few periods held back from fitting.
// Bias is the tracking signal: running sum of errors divided by the mean absolute deviation (MAD).
// Bad input throws TypeError, which the routes turn into a 400.

const BIAS_LIMIT = 4;
const MAX_HORIZON = 104;
const MAX_POINTS = 1000;
const MAX_PERIODS = 520;
const MIN_POINTS_FOR_HOLDOUT = 4;
const DEFAULT_SEASON_LENGTH = 12;
const SMA_WINDOWS = [2, 3, 4, 6, 12];
const FINE_GRID = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9];
const COARSE_GRID = [0.1, 0.3, 0.5, 0.7, 0.9];
const TIE = 1e-9;
const MODEL_ORDER = ['moving_average', 'exponential_smoothing', 'holt', 'holt_winters'];

const round4 = (value) => Math.round(value * 10000) / 10000;
const sum = (values) => values.reduce((total, value) => total + value, 0);
const mean = (values) => (values.length ? sum(values) / values.length : 0);

const validateSeries = (series) => {
  if (!Array.isArray(series)) throw new TypeError('History must be a list of numbers');
  if (series.length > MAX_POINTS) throw new TypeError(`History can have at most ${MAX_POINTS} periods`);
  return series.map((raw) => {
    const value = typeof raw === 'string' && raw.trim() !== '' ? Number(raw) : raw;
    if (typeof value !== 'number' || !Number.isFinite(value)) throw new TypeError('History values must be numbers');
    if (value < 0) throw new TypeError('History values cannot be negative');
    return value;
  });
};

const validateHorizon = (horizon) => {
  if (!Number.isInteger(horizon) || horizon < 1 || horizon > MAX_HORIZON) {
    throw new TypeError(`Horizon must be a whole number from 1 to ${MAX_HORIZON}`);
  }
  return horizon;
};

const validateRate = (value, label) => {
  if (typeof value !== 'number' || !(value >= 0 && value <= 1)) throw new TypeError(`${label} must be between 0 and 1`);
  return value;
};

// Each model returns one-step-ahead fitted values (null where it cannot fit yet) and the forecast ahead.

const movingAverage = (series, { window, horizon }) => {
  if (!Number.isInteger(window) || window < 1) throw new TypeError('Window must be a whole number of at least 1');
  const fitted = series.map((_, index) => (index >= window ? mean(series.slice(index - window, index)) : null));
  const last = mean(series.slice(-window));
  return { fitted, forecast: new Array(horizon).fill(last) };
};

const exponentialSmoothing = (series, { alpha, horizon }) => {
  validateRate(alpha, 'Alpha');
  if (series.length === 0) return { fitted: [], forecast: new Array(horizon).fill(0) };
  let level = series[0];
  const fitted = [null];
  for (let index = 1; index < series.length; index += 1) {
    fitted.push(level);
    level = alpha * series[index] + (1 - alpha) * level;
  }
  return { fitted, forecast: new Array(horizon).fill(level) };
};

const holt = (series, { alpha, beta, horizon }) => {
  validateRate(alpha, 'Alpha');
  validateRate(beta, 'Beta');
  if (series.length < 2) throw new TypeError('Holt needs at least 2 periods');
  let level = series[0];
  let trend = series[1] - series[0];
  const fitted = [null];
  for (let index = 1; index < series.length; index += 1) {
    fitted.push(level + trend);
    const nextLevel = alpha * series[index] + (1 - alpha) * (level + trend);
    trend = beta * (nextLevel - level) + (1 - beta) * trend;
    level = nextLevel;
  }
  const forecast = Array.from({ length: horizon }, (_, step) => level + (step + 1) * trend);
  return { fitted, forecast };
};

const holtWinters = (series, { alpha, beta, gamma, seasonLength, horizon }) => {
  validateRate(alpha, 'Alpha');
  validateRate(beta, 'Beta');
  validateRate(gamma, 'Gamma');
  const m = seasonLength;
  if (!Number.isInteger(m) || m < 2) throw new TypeError('Season length must be a whole number of at least 2');
  if (series.length < 2 * m) throw new TypeError('Holt-Winters needs at least two full seasons');

  const firstMean = mean(series.slice(0, m));
  const secondMean = mean(series.slice(m, 2 * m));
  let trend = (secondMean - firstMean) / m;
  // The first season's mean sits in the middle of the season, so move it to the season's last period.
  let level = firstMean + trend * ((m - 1) / 2);
  const seasonal = series.slice(0, m).map((value, index) => value - (firstMean + trend * (index - (m - 1) / 2)));
  const fitted = new Array(m).fill(null);

  for (let index = m; index < series.length; index += 1) {
    const season = seasonal[index - m];
    fitted.push(level + trend + season);
    const nextLevel = alpha * (series[index] - season) + (1 - alpha) * (level + trend);
    trend = beta * (nextLevel - level) + (1 - beta) * trend;
    seasonal.push(gamma * (series[index] - nextLevel) + (1 - gamma) * season);
    level = nextLevel;
  }
  const n = series.length;
  const forecast = Array.from({ length: horizon }, (_, step) => level + (step + 1) * trend + seasonal[n - m + (step % m)]);
  return { fitted, forecast };
};

const accuracy = (actual, predicted) => {
  if (actual.length === 0 || actual.length !== predicted.length) return null;
  const errors = actual.map((value, index) => value - predicted[index]);
  const mae = mean(errors.map(Math.abs));
  const nonZero = actual.map((value, index) => ({ value, error: errors[index] })).filter(({ value }) => value !== 0);
  const mape = nonZero.length ? mean(nonZero.map(({ value, error }) => Math.abs(error) / value)) * 100 : null;
  return { mae: round4(mae), mape: mape === null ? null : round4(mape) };
};

// Positive signal: actual demand keeps beating the forecast (under-forecast). Negative: over-forecast.
const trackingSignal = (actual, predicted) => {
  const errors = actual.map((value, index) => value - predicted[index]);
  const cumulative = sum(errors);
  const mad = mean(errors.map(Math.abs));
  const signal = mad === 0 ? 0 : cumulative / mad;
  const biased = Math.abs(signal) > BIAS_LIMIT;
  let direction = 'none';
  if (biased) direction = signal > 0 ? 'under_forecast' : 'over_forecast';
  return {
    cumulative_error: round4(cumulative),
    mad: round4(mad),
    tracking_signal: round4(signal),
    biased,
    direction,
    periods: errors.length
  };
};

const fittedPairs = (series, fitted) => series
  .map((value, index) => ({ actual: value, predicted: fitted[index] }))
  .filter(({ predicted }) => predicted !== null);

const sse = (series, fitted) => sum(fittedPairs(series, fitted).map(({ actual, predicted }) => (actual - predicted) ** 2));

// Pick the parameters with the lowest one-step squared error; the first in grid order wins a tie.
const bestOf = (options, run, series) => {
  let best = null;
  for (const params of options) {
    const score = sse(series, run(series, params).fitted);
    if (!best || score < best.score - TIE) best = { params, score };
  }
  return best.params;
};

const gridFor = (model, seasonLength, length) => {
  if (model === 'moving_average') {
    const windows = SMA_WINDOWS.filter((window) => window < length);
    return (windows.length ? windows : [Math.max(1, length)]).map((window) => ({ window }));
  }
  if (model === 'exponential_smoothing') return FINE_GRID.map((alpha) => ({ alpha }));
  if (model === 'holt') return FINE_GRID.flatMap((alpha) => FINE_GRID.map((beta) => ({ alpha, beta })));
  return COARSE_GRID.flatMap((alpha) => COARSE_GRID.flatMap((beta) =>
    COARSE_GRID.map((gamma) => ({ alpha, beta, gamma, seasonLength }))));
};

const RUNNERS = {
  moving_average: movingAverage,
  exponential_smoothing: exponentialSmoothing,
  holt,
  holt_winters: holtWinters
};

const modelsFor = (length, seasonLength) => MODEL_ORDER.filter((model) => {
  if (model === 'holt') return length >= 3;
  if (model === 'holt_winters') return length >= 2 * seasonLength;
  return true;
});

const fitModel = (model, series, seasonLength, horizon) => {
  const run = (data, params) => RUNNERS[model](data, { ...params, horizon });
  const params = bestOf(gridFor(model, seasonLength, series.length), run, series);
  return { params, ...run(series, params) };
};

const clean = (values) => values.map((value) => round4(Math.max(0, value)));

const publicParams = (params) => {
  const { seasonLength, ...rest } = params;
  return seasonLength ? { ...rest, season_length: seasonLength } : rest;
};

const holdoutSize = (length, horizon) => Math.max(1, Math.min(horizon, Math.floor(length / 4)));

const readOptions = (options) => {
  const horizon = validateHorizon(options.horizon);
  const seasonLength = options.seasonLength === undefined ? DEFAULT_SEASON_LENGTH : options.seasonLength;
  if (!Number.isInteger(seasonLength) || seasonLength < 2 || seasonLength > 52) {
    throw new TypeError('Season length must be a whole number from 2 to 52');
  }
  return { horizon, seasonLength };
};

const forecastDemand = (history, options = {}) => {
  const series = validateSeries(history);
  const { horizon, seasonLength } = readOptions(options);

  if (series.length === 0) {
    return { model: 'none', params: {}, forecast: new Array(horizon).fill(0), accuracy: null, bias: null, candidates: [], note: 'No sales history yet' };
  }
  if (series.length < MIN_POINTS_FOR_HOLDOUT) {
    const { forecast } = movingAverage(series, { window: series.length, horizon });
    return {
      model: 'moving_average', params: { window: series.length }, forecast: clean(forecast),
      accuracy: null, bias: null, candidates: [], note: 'Too little history to test accuracy'
    };
  }

  const holdout = holdoutSize(series.length, horizon);
  const training = series.slice(0, series.length - holdout);
  const actualHeldBack = series.slice(-holdout);

  const candidates = modelsFor(training.length, seasonLength).map((model) => {
    const fit = fitModel(model, training, seasonLength, holdout);
    return { model, params: publicParams(fit.params), ...accuracy(actualHeldBack, clean(fit.forecast)) };
  });
  // Lowest MAE wins; on a tie the simpler model (earlier in MODEL_ORDER) is kept.
  const winner = candidates.reduce((best, candidate) => (candidate.mae < best.mae - TIE ? candidate : best));

  const final = fitModel(winner.model, series, seasonLength, horizon);
  const pairs = fittedPairs(series, final.fitted);
  const bias = pairs.length
    ? trackingSignal(pairs.map(({ actual }) => actual), pairs.map(({ predicted }) => predicted))
    : null;

  return {
    model: winner.model,
    params: publicParams(final.params),
    forecast: clean(final.forecast),
    accuracy: { mae: winner.mae, mape: winner.mape, holdout_periods: holdout },
    bias,
    candidates
  };
};

// ---- Turning dated stock movements into a demand series ----

const DATE = /^\d{4}-\d{2}-\d{2}/;
const DAY_MS = 86400000;

const toDay = (value, label) => {
  if (typeof value !== 'string' || !DATE.test(value)) throw new TypeError(`${label} must be a date (YYYY-MM-DD)`);
  const day = new Date(`${value.slice(0, 10)}T00:00:00Z`);
  if (Number.isNaN(day.getTime())) throw new TypeError(`${label} must be a real date`);
  return day;
};

const mondayOf = (day) => new Date(day.getTime() - ((day.getUTCDay() + 6) % 7) * DAY_MS);
const monthKey = (day) => day.toISOString().slice(0, 7);
const dayKey = (day) => day.toISOString().slice(0, 10);

const periodKeys = (period, from, to) => {
  const keys = [];
  if (period === 'month') {
    const cursor = new Date(Date.UTC(from.getUTCFullYear(), from.getUTCMonth(), 1));
    while (cursor <= to && keys.length <= MAX_PERIODS) {
      keys.push(monthKey(cursor));
      cursor.setUTCMonth(cursor.getUTCMonth() + 1);
    }
  } else {
    for (let cursor = mondayOf(from); cursor <= to && keys.length <= MAX_PERIODS; cursor = new Date(cursor.getTime() + 7 * DAY_MS)) {
      keys.push(dayKey(cursor));
    }
  }
  if (keys.length > MAX_PERIODS) throw new TypeError(`Choose a range of at most ${MAX_PERIODS} periods`);
  return keys;
};

// rows: [{ date, quantity }] where quantity is units that left stock (positive).
const aggregateToPeriods = (rows, { period, from, to }) => {
  if (period !== 'month' && period !== 'week') throw new TypeError('Period must be month or week');
  if (!Array.isArray(rows)) throw new TypeError('Rows must be a list');
  const start = toDay(from, 'From');
  const end = toDay(to, 'To');
  if (end < start) throw new TypeError('To must be on or after From');

  const periods = periodKeys(period, start, end);
  const totals = new Map(periods.map((key) => [key, 0]));
  for (const row of rows) {
    const day = toDay(row?.date, 'Movement date');
    const quantity = Number(row?.quantity);
    if (!Number.isFinite(quantity) || quantity < 0) throw new TypeError('Movement quantities must be zero or more');
    if (day < start || day > end) continue;
    const key = period === 'month' ? monthKey(day) : dayKey(mondayOf(day));
    if (totals.has(key)) totals.set(key, totals.get(key) + quantity);
  }
  return { periods, series: periods.map((key) => round4(totals.get(key))) };
};

module.exports = {
  BIAS_LIMIT,
  MAX_HORIZON,
  MAX_PERIODS,
  validateSeries,
  movingAverage,
  exponentialSmoothing,
  holt,
  holtWinters,
  accuracy,
  trackingSignal,
  forecastDemand,
  aggregateToPeriods
};
