// Revenue forecasting, worked out in the open so every number can be explained.
//
// 1. Seasonal model (24 months or more of history): classical multiplicative decomposition.
//    A centred 12-month moving average gives the underlying level; each calendar month's
//    seasonal index is the average of actual / level for that month, scaled so the twelve
//    average 1. Revenue divided by its index is fitted with a straight line (least squares),
//    and the forecast is that line carried forward, times the month's index.
//    Months more than double, or under 40% of, the line are one-offs (a big single order, say):
//    they are left out of the line and marked on the chart.
// 2. With 6 to 23 months there are too few years to measure seasons, so it is the straight
//    line on its own. With fewer than 6 it is the average month, and says so.
// 3. Back-test: for each of the last months (up to 6), the model is fitted only on the months
//    before it and asked for that month. MAPE is the average of |actual - forecast| / actual.
//    The same is done for a naive guess (same month last year, or last month), so the model's
//    score has something honest to be compared with.
// 4. The 80% range comes from how far the back-test missed (root mean squared percentage error),
//    widening a little each month further out.
// 5. Blended: for the next three months, open deals weighted by their stage's chance are mixed in
//    (50%, 30% and 15%), because the pipeline says more about next month than about next year.

export type Point = { month: string; revenue: number; source?: string };
export type Method = 'seasonal' | 'trend' | 'average';
export type Fit = {
  method: Method;
  level: number; slope: number;
  seasonal: number[] | null; // index by calendar month, 0 = January
  fitted: number[];
};
export type Backtest = {
  rows: { month: string; actual: number; forecast: number; naive: number; error: number; naiveError: number }[];
  mape: number | null; naiveMape: number | null; rmspe: number | null;
  typicalMape: number | null; oneOffs: string[];
};
export type ForecastRow = {
  month: string; statistical: number; pipeline: number; weight: number; blended: number; low: number; high: number;
};

const Z80 = 1.2816;
export const PIPELINE_WEIGHTS = [0.5, 0.3, 0.15];

const monthIndex = (month: string) => Number(month.slice(5, 7)) - 1;
export const addMonths = (month: string, n: number) => {
  const y = Number(month.slice(0, 4));
  const m = Number(month.slice(5, 7)) - 1 + n;
  const year = y + Math.floor(m / 12);
  const mm = ((m % 12) + 12) % 12;
  return `${year}-${String(mm + 1).padStart(2, '0')}-01`;
};

const mean = (v: number[]) => (v.length ? v.reduce((s, x) => s + x, 0) / v.length : 0);

// Least squares y = a + b x for x = 0..n-1
const line = (y: number[]) => {
  const n = y.length;
  if (n < 2) return { a: y[0] || 0, b: 0 };
  const mx = (n - 1) / 2;
  const my = mean(y);
  let num = 0, den = 0;
  y.forEach((v, x) => { num += (x - mx) * (v - my); den += (x - mx) ** 2; });
  const b = den ? num / den : 0;
  return { a: my - b * mx, b };
};

// One-off months (more than double, or under 40% of, the first fitted line) would drag the trend,
// so they are replaced by the line's value and the line is fitted again
export const ONE_OFF_HIGH = 2;
export const ONE_OFF_LOW = 0.4;
const robustLine = (y: number[]) => {
  const first = line(y);
  const cleaned = y.map((v, x) => {
    const f = first.a + first.b * x;
    return f > 0 && (v / f > ONE_OFF_HIGH || v / f < ONE_OFF_LOW) ? f : v;
  });
  return line(cleaned);
};

export function methodFor(n: number): Method {
  if (n >= 24) return 'seasonal';
  if (n >= 6) return 'trend';
  return 'average';
}

export function fit(series: Point[]): Fit {
  const y = series.map((p) => Number(p.revenue) || 0);
  const n = y.length;
  const method = methodFor(n);
  if (method === 'average') {
    const avg = mean(y);
    return { method, level: avg, slope: 0, seasonal: null, fitted: y.map(() => avg) };
  }
  if (method === 'trend') {
    const { a, b } = robustLine(y);
    return { method, level: a, slope: b, seasonal: null, fitted: y.map((_, x) => a + b * x) };
  }
  // Centred 2x12 moving average
  const ratios: number[][] = Array.from({ length: 12 }, () => []);
  for (let t = 6; t < n - 6; t += 1) {
    let sum = 0.5 * y[t - 6] + 0.5 * y[t + 6];
    for (let k = t - 5; k <= t + 5; k += 1) sum += y[k];
    const ma = sum / 12;
    if (ma > 0) ratios[monthIndex(series[t].month)].push(y[t] / ma);
  }
  let seasonal = ratios.map((r) => (r.length ? mean(r) : 1));
  const norm = mean(seasonal) || 1;
  seasonal = seasonal.map((s) => s / norm);
  const deseasoned = y.map((v, t) => v / (seasonal[monthIndex(series[t].month)] || 1));
  const { a, b } = robustLine(deseasoned);
  return { method, level: a, slope: b, seasonal, fitted: y.map((_, t) => (a + b * t) * seasonal[monthIndex(series[t].month)]) };
}

// The model's value h months after the last fitted month (h = 1 is the next month)
export function project(model: Fit, series: Point[], h: number) {
  const n = series.length;
  const month = addMonths(series[n - 1].month, h);
  const base = model.level + model.slope * (n - 1 + h);
  const value = model.seasonal ? base * model.seasonal[monthIndex(month)] : base;
  return { month, value: Math.max(0, value) };
}

export function backtest(series: Point[], holdouts = 6): Backtest {
  const n = series.length;
  const start = Math.max(3, n - holdouts);
  const rows: Backtest['rows'] = [];
  for (let i = start; i < n; i += 1) {
    const train = series.slice(0, i);
    const model = fit(train);
    const forecast = project(model, train, 1).value;
    const actual = Number(series[i].revenue) || 0;
    const naive = i >= 12 ? Number(series[i - 12].revenue) || 0 : Number(series[i - 1].revenue) || 0;
    if (actual <= 0) continue;
    rows.push({
      month: series[i].month, actual, forecast, naive,
      error: (forecast - actual) / actual, naiveError: (naive - actual) / actual
    });
  }
  if (!rows.length) return { rows, mape: null, naiveMape: null, rmspe: null, typicalMape: null, oneOffs: [] };
  // The same score leaving out one-off months, shown beside the full score, never instead of it
  const typical = rows.filter((r) => r.forecast > 0 && r.actual / r.forecast <= ONE_OFF_HIGH && r.actual / r.forecast >= ONE_OFF_LOW);
  return {
    rows,
    mape: mean(rows.map((r) => Math.abs(r.error))) * 100,
    naiveMape: mean(rows.map((r) => Math.abs(r.naiveError))) * 100,
    rmspe: Math.sqrt(mean(rows.map((r) => r.error ** 2))),
    typicalMape: typical.length && typical.length < rows.length ? mean(typical.map((r) => Math.abs(r.error))) * 100 : null,
    oneOffs: rows.filter((r) => !typical.includes(r)).map((r) => r.month)
  };
}

// Months well above or below what the model expected, worth a note on the chart
export function unusual(series: Point[], model: Fit) {
  return series
    .map((p, t) => ({ month: p.month, actual: Number(p.revenue), fitted: model.fitted[t] }))
    .filter((p) => p.fitted > 0 && (p.actual / p.fitted > ONE_OFF_HIGH || p.actual / p.fitted < ONE_OFF_LOW));
}

export function forecast(series: Point[], pipeline: { month: string; weighted: number }[], horizon = 12) {
  const model = fit(series);
  const test = backtest(series);
  // The miss to plan around: the back-test's, or 25% when there is too little history to test
  const spread = test.rmspe ?? 0.25;
  const rows: ForecastRow[] = [];
  for (let h = 1; h <= horizon; h += 1) {
    const { month, value } = project(model, series, h);
    const pipe = pipeline.find((p) => p.month.slice(0, 7) === month.slice(0, 7));
    const pipelineValue = pipe ? Number(pipe.weighted) || 0 : 0;
    const weight = pipelineValue > 0 ? PIPELINE_WEIGHTS[h - 1] || 0 : 0;
    const blended = (1 - weight) * value + weight * pipelineValue;
    const width = Z80 * spread * Math.sqrt(1 + (h - 1) / 6);
    rows.push({ month, statistical: value, pipeline: pipelineValue, weight, blended, low: Math.max(0, blended * (1 - width)), high: blended * (1 + width) });
  }
  return { model, test, rows, spread };
}

export const METHOD_TEXT: Record<Method, string> = {
  seasonal: 'Seasonal model: the underlying trend, times how each calendar month usually compares with the year around it.',
  trend: 'Straight-line trend. There is less than two years of history, so seasons can’t be measured yet.',
  average: 'The average month. There is less than six months of history, so there is no trend to follow yet.'
};
