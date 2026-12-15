// Rolling forecasts, budget vs actual vs forecast variance and zero-based budget ranking.
// Pure functions: no database, no clock, no AI. Months are 'YYYY-MM' strings; amounts are rounded
// to cents. Revenue and expense amounts are both positive in their natural direction
// (revenue = credit - debit, expense = debit - credit), as accounting.budget_vs_actual does.

const MONTH = /^(\d{4})-(0[1-9]|1[0-2])$/;
const METHODS = ['keep_budget', 'run_rate', 'prior_year_growth', 'trend'];
const LEVELS = ['base', 'incremental'];
const RULES = ['both', 'either'];
const MAX_HORIZON = 60;

const fail = (message) => { throw Object.assign(new Error(message), { status: 400 }); };

function toCents(value) {
  const number = Number(value);
  if (!Number.isFinite(number)) fail('Amount must be a number');
  return Math.sign(number) * Math.round(Math.abs(number) * 100 + 1e-7);
}
const money = (value) => toCents(value) / 100;

function checkMonth(month, label = 'Month') {
  if (typeof month !== 'string' || !MONTH.test(month)) fail(`${label} must be YYYY-MM`);
  return month;
}

function addMonths(month, count) {
  const [, y, m] = checkMonth(month).match(MONTH);
  const index = Number(y) * 12 + (Number(m) - 1) + count;
  return `${Math.floor(index / 12)}-${String((index % 12) + 1).padStart(2, '0')}`;
}

function monthDistance(from, to) {
  const [, fy, fm] = checkMonth(from).match(MONTH);
  const [, ty, tm] = checkMonth(to).match(MONTH);
  return (Number(ty) - Number(fy)) * 12 + (Number(tm) - Number(fm));
}

function monthsBetween(from, to) {
  const count = monthDistance(from, to);
  return count < 0 ? [] : Array.from({ length: count + 1 }, (_, i) => addMonths(from, i));
}

const has = (map, key) => Object.prototype.hasOwnProperty.call(map || {}, key);

function wholeNumber(value, fallback, min, max, label) {
  const number = value === undefined || value === null ? fallback : Number(value);
  if (!Number.isInteger(number) || number < min || number > max) fail(`${label} must be a whole number from ${min} to ${max}`);
  return number;
}

// ---- Rolling forecast ----------------------------------------------------------------------------

// Closed actuals for the last `count` months up to the close. A closed month inside the forecast
// counts as 0 when nothing was posted; months before the forecast only count when they have data.
function closedSample(input, count) {
  if (!input.closedThrough) return [];
  return monthsBetween(addMonths(input.closedThrough, -(count - 1)), input.closedThrough)
    .filter((month) => has(input.actuals, month) || month >= input.startMonth)
    .map((month) => ({ x: monthDistance(input.closedThrough, month), y: Number(input.actuals[month] || 0) }));
}

const average = (points) => points.reduce((sum, p) => sum + p.y, 0) / points.length;

function leastSquares(points) {
  const n = points.length;
  const meanX = points.reduce((s, p) => s + p.x, 0) / n;
  const meanY = average(points);
  const sxx = points.reduce((s, p) => s + (p.x - meanX) ** 2, 0);
  const slope = sxx === 0 ? 0 : points.reduce((s, p) => s + (p.x - meanX) * (p.y - meanY), 0) / sxx;
  return { slope, intercept: meanY - slope * meanX };
}

function normaliseForecastInput(raw) {
  const input = raw || {};
  const startMonth = checkMonth(input.startMonth, 'Start month');
  const closedThrough = input.closedThrough ? checkMonth(input.closedThrough, 'Closed through') : null;
  const horizonMonths = wholeNumber(input.horizonMonths, 12, 1, MAX_HORIZON, 'The horizon');
  if (!METHODS.includes(input.method)) fail(`method must be one of ${METHODS.join(', ')}`);
  const growthPct = input.growthPct === undefined || input.growthPct === null ? 0 : Number(input.growthPct);
  if (!Number.isFinite(growthPct) || growthPct < -100 || growthPct > 1000) fail('Growth % must be from -100 to 1000');
  return {
    startMonth, closedThrough, horizonMonths, method: input.method, growthPct,
    runRateMonths: wholeNumber(input.runRateMonths, 3, 1, 24, 'Run-rate months'),
    trendMonths: wholeNumber(input.trendMonths, 6, 2, 36, 'Trend months'),
    budget: input.budget || {},
    actuals: input.actuals || {},
  };
}

function projector(input, warnings) {
  const fromBudget = (month) => {
    if (!has(input.budget, month)) warnings.add('Some months have no budget, so 0 was used');
    return { amount: Number(input.budget[month] || 0), basis: 'budget' };
  };
  const runRate = () => {
    const sample = closedSample(input, input.runRateMonths);
    if (!sample.length) return null;
    const amount = average(sample);
    if (amount < 0) warnings.add('The run-rate is negative (more credits than debits in the recent months)');
    return amount;
  };

  if (input.method === 'keep_budget') return (month) => fromBudget(month);

  if (input.method === 'run_rate') {
    const rate = runRate();
    if (rate === null) warnings.add('No closed actuals yet, so the budget was used');
    return (month) => (rate === null ? fromBudget(month) : { amount: rate, basis: 'run_rate' });
  }

  if (input.method === 'trend') {
    const sample = closedSample(input, input.trendMonths);
    if (sample.length >= 2) {
      const line = leastSquares(sample);
      return (month) => {
        const amount = line.intercept + line.slope * monthDistance(input.closedThrough, month);
        if (amount < 0) warnings.add('The trend goes below zero in some months');
        return { amount, basis: 'trend' };
      };
    }
    const rate = runRate();
    warnings.add(rate === null ? 'No closed actuals yet, so the budget was used' : 'Too few closed months for a trend, so the run-rate was used');
    return (month) => (rate === null ? fromBudget(month) : { amount: rate, basis: 'run_rate' });
  }

  // prior_year_growth: same month last year (this forecast's own figure if it has one) x (1 + growth %)
  return (month, known) => {
    const lastYear = addMonths(month, -12);
    const base = has(known, lastYear) ? known[lastYear] : has(input.actuals, lastYear) ? Number(input.actuals[lastYear]) : null;
    if (base === null) {
      warnings.add('Some months have no prior-year figure, so the budget was used');
      return fromBudget(month);
    }
    return { amount: base * (1 + input.growthPct / 100), basis: 'prior_year' };
  };
}

// Locks closed months to actuals and re-projects the rest. The window always holds horizonMonths
// open months after the close, so each newly closed month extends the end by one month.
function buildRollingForecast(raw) {
  const input = normaliseForecastInput(raw);
  const { startMonth, closedThrough, horizonMonths } = input;
  const afterClose = closedThrough ? addMonths(closedThrough, 1) : startMonth;
  const firstOpenMonth = afterClose > startMonth ? afterClose : startMonth;
  const endMonth = addMonths(firstOpenMonth, horizonMonths - 1);
  const warnings = new Set();
  const project = projector(input, warnings);
  const known = {};
  const months = monthsBetween(startMonth, endMonth).map((month) => {
    if (month < firstOpenMonth) {
      const amount = money(input.actuals[month] || 0);
      known[month] = amount;
      return { month, amount, source: 'actual', locked: true, basis: 'actual' };
    }
    const projected = project(month, known);
    const amount = money(projected.amount);
    known[month] = amount;
    return { month, amount, source: 'forecast', locked: false, basis: projected.basis };
  });
  const total = months.reduce((sum, m) => sum + toCents(m.amount), 0) / 100;
  return { startMonth, closedThrough, firstOpenMonth, endMonth, method: input.method, months, total, warnings: [...warnings] };
}

// ---- Variance ------------------------------------------------------------------------------------

function normaliseThresholds(raw) {
  const t = raw || {};
  const read = (value, label) => {
    if (value === undefined || value === null || value === '') return null;
    const number = Number(value);
    if (!Number.isFinite(number) || number < 0) fail(`${label} must be zero or more`);
    return number;
  };
  const rule = t.rule || 'both';
  if (!RULES.includes(rule)) fail(`Materiality rule must be one of ${RULES.join(', ')}`);
  return { abs: read(t.abs, 'Materiality amount'), pct: read(t.pct, 'Materiality %'), rule };
}

// Variance of `compared` (actual or forecast) against budget. Amount and % are compared - budget;
// direction says whether that is good news for this account type. A zero budget has no %, and any
// non-zero amount against it passes the % test.
function varianceFor(type, budget, compared, thresholds) {
  const t = normaliseThresholds(thresholds);
  const diffCents = toCents(compared) - toCents(budget);
  const amount = diffCents / 100;
  const budgetCents = toCents(budget);
  const pct = budgetCents === 0 ? null : Math.round((diffCents / Math.abs(budgetCents)) * 1000) / 10;
  let direction = 'on_budget';
  if (diffCents !== 0) {
    const good = type === 'revenue' ? diffCents > 0 : diffCents < 0;
    direction = good ? 'favourable' : 'unfavourable';
  }
  const checks = [];
  if (t.abs !== null) checks.push(Math.abs(amount) >= t.abs);
  if (t.pct !== null) checks.push(pct === null ? diffCents !== 0 : Math.abs(pct) >= t.pct);
  const material = diffCents !== 0 && checks.length > 0 && (t.rule === 'both' ? checks.every(Boolean) : checks.some(Boolean));
  return { amount, pct, direction, material };
}

const sumCents = (map, months) => months.reduce((sum, m) => sum + toCents((map || {})[m] || 0), 0) / 100;

// accounts: [{ accountId, costCenterId, type, budget: {month: n}, actual: {month: n}, forecast: {month: n} }]
// Months up to throughMonth are closed (actual); later months use the forecast, or the budget
// when there is no forecast for that month.
function analyseVariance({ accounts, throughMonth, thresholds }) {
  checkMonth(throughMonth, 'Through month');
  const t = normaliseThresholds(thresholds);
  const needsExplanation = [];
  const rows = (accounts || []).map((account) => {
    const keys = new Set([...Object.keys(account.budget || {}), ...Object.keys(account.actual || {}), ...Object.keys(account.forecast || {})]);
    const months = [...keys].map((m) => checkMonth(m)).sort();
    const closed = months.filter((m) => m <= throughMonth);
    const open = months.filter((m) => m > throughMonth);
    const outlookOf = (m) => (m <= throughMonth ? (account.actual || {})[m] || 0
      : has(account.forecast, m) ? account.forecast[m] : (account.budget || {})[m] || 0);
    const ref = { accountId: account.accountId, costCenterId: account.costCenterId || null };

    const monthRows = months.map((month) => {
      const budget = money((account.budget || {})[month] || 0);
      const isClosed = month <= throughMonth;
      const actual = isClosed ? money((account.actual || {})[month] || 0) : null;
      const forecast = money(outlookOf(month));
      const actualVsBudget = isClosed ? varianceFor(account.type, budget, actual, t) : null;
      const forecastVsBudget = isClosed ? null : varianceFor(account.type, budget, forecast, t);
      const flagged = actualVsBudget || forecastVsBudget;
      if (flagged.material) needsExplanation.push({ ...ref, scope: 'month', month, variance: flagged });
      return { month, closed: isClosed, budget, actual, forecast, actualVsBudget, forecastVsBudget };
    });

    const ytdBudget = sumCents(account.budget, closed);
    const ytdActual = sumCents(account.actual, closed);
    const ytd = { throughMonth, budget: ytdBudget, actual: ytdActual, variance: varianceFor(account.type, ytdBudget, ytdActual, t) };
    if (ytd.variance.material) needsExplanation.push({ ...ref, scope: 'ytd', month: throughMonth, variance: ytd.variance });

    const fullBudget = sumCents(account.budget, months);
    const outlook = (closed.reduce((s, m) => s + toCents(outlookOf(m)), 0) + open.reduce((s, m) => s + toCents(outlookOf(m)), 0)) / 100;
    const fullYear = { budget: fullBudget, outlook, variance: varianceFor(account.type, fullBudget, outlook, t) };
    if (fullYear.variance.material) needsExplanation.push({ ...ref, scope: 'full_year', month: months.at(-1) || throughMonth, variance: fullYear.variance });

    return { ...ref, type: account.type, months: monthRows, ytd, fullYear };
  });
  return { throughMonth, thresholds: t, accounts: rows, needsExplanation };
}

// ---- Zero-based budgeting --------------------------------------------------------------------------

// packages: [{ id, lineKey, level: 'base'|'incremental', priority (1 = first), amount }]
// Ranks by priority, then base before incremental, then smaller amount, then id, and funds in that
// order up to `fundUpTo`. By default funding stops at the first package that does not fit (the
// cut-off line); allowSkip lets smaller packages further down still be funded. An incremental
// package is only funded when its line's base package (if the line has one) was funded before it.
function rankPackages(packages, fundUpTo, options = {}) {
  const available = Number(fundUpTo);
  if (!Number.isFinite(available) || available < 0) fail('The amount to fund must be zero or more');
  const list = (packages || []).map((p) => {
    if (!Number.isInteger(Number(p.priority)) || Number(p.priority) < 1) fail('Each package needs a priority of 1 or more');
    if (!LEVELS.includes(p.level)) fail('Each package level must be base or incremental');
    const amount = Number(p.amount);
    if (!Number.isFinite(amount) || amount < 0) fail('Each package amount must be zero or more');
    return { ...p, priority: Number(p.priority), amountCents: toCents(amount) };
  });
  const ordered = [...list].sort((a, b) => a.priority - b.priority
    || LEVELS.indexOf(a.level) - LEVELS.indexOf(b.level)
    || a.amountCents - b.amountCents
    || String(a.id).localeCompare(String(b.id)));

  const linesWithBase = new Set(list.filter((p) => p.level === 'base').map((p) => p.lineKey));
  const fundedBases = new Set();
  let remaining = toCents(available);
  let requested = 0;
  let funded = 0;
  let stopped = false;
  let cutoffRank = 0;

  const ranked = ordered.map((p, index) => {
    requested += p.amountCents;
    const out = { id: p.id, lineKey: p.lineKey, level: p.level, priority: p.priority, rank: index + 1, amount: p.amountCents / 100, cumulative: requested / 100 };
    let reason = null;
    if (stopped) reason = 'Below the cut-off line';
    else if (p.level === 'incremental' && linesWithBase.has(p.lineKey) && !fundedBases.has(p.lineKey)) reason = 'The base package for this line is not funded';
    else if (p.amountCents > remaining) reason = 'Does not fit in what is left';
    if (reason) {
      if (!options.allowSkip) stopped = true;
      return { ...out, funded: false, reason, fundedCumulative: funded / 100 };
    }
    remaining -= p.amountCents;
    funded += p.amountCents;
    cutoffRank = index + 1;
    if (p.level === 'base') fundedBases.add(p.lineKey);
    return { ...out, funded: true, reason: null, fundedCumulative: funded / 100 };
  });

  return { fundUpTo: money(available), requested: requested / 100, funded: funded / 100, remaining: remaining / 100, cutoffRank, ranked };
}

module.exports = {
  METHODS,
  LEVELS,
  MAX_HORIZON,
  toCents,
  checkMonth,
  addMonths,
  monthsBetween,
  buildRollingForecast,
  normaliseThresholds,
  varianceFor,
  analyseVariance,
  rankPackages,
};
