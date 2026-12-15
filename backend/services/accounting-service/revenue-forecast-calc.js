// Revenue forecasting: blends three sources into one monthly revenue forecast, and projects when
// open AR will actually be collected. Pure functions: no database, no clock, no AI.
//
// Reuses: month arithmetic (addMonths, monthsBetween, checkMonth) and the cents-safe rounding from
// ./rolling-budget-calc.js, and the overdue-risk day buckets (daysFactor) from ./ar-credit-calc.js,
// so a day counts the same way here as it does in the collections queue.
//
// Three inputs per month, added together for the revenue forecast:
//   1. scheduled  - contracted / deferred revenue already on the books for that month
//      (accounting.revenue_schedules + revenue_lines, or revenue.revenue_contracts), high confidence.
//   2. runRate     - the recent historical average (or a trend), carried forward for revenue that
//      is not already covered by a schedule - new/ad-hoc sales the business keeps making.
// A third line, projectedCollections, answers a different question - not how much revenue will be
// booked, but how much cash from open invoices is likely to actually come in, and when, using the
// same overdue-risk weighting the collections queue uses.

const { addMonths, monthsBetween, checkMonth, toCents } = require('./rolling-budget-calc');
const { daysFactor } = require('./ar-credit-calc');

const MAX_HORIZON = 36;
const DAY_MS = 24 * 60 * 60 * 1000;
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const NOT_YET_DUE_BASE = 0.95;
const NOT_YET_DUE_RISK_SPAN = 0.15; // knocked off NOT_YET_DUE_BASE for a score of 0; none knocked off for 100
const NO_SCORE_PROBABILITY = 0.9; // used when a customer has no credit score at all

const fail = (message) => { throw Object.assign(new Error(message), { status: 400 }); };
const has = (map, key) => Object.prototype.hasOwnProperty.call(map || {}, key);
const money = (value) => toCents(value) / 100;
const num = (value) => {
  const number = Number(value);
  return Number.isFinite(number) ? number : 0;
};

function wholeNumber(value, fallback, min, max, label) {
  const number = value === undefined || value === null ? fallback : Number(value);
  if (!Number.isInteger(number) || number < min || number > max) fail(`${label} must be a whole number from ${min} to ${max}`);
  return number;
}

function toDay(value) {
  if (!value || typeof value !== 'string' || !DATE.test(value.slice(0, 10))) return null;
  const time = Date.parse(value.slice(0, 10));
  return Number.isFinite(time) ? Math.floor(time / DAY_MS) : null;
}

function toMonth(dateLike) {
  if (!dateLike || typeof dateLike !== 'string' || dateLike.length < 7) return null;
  const month = dateLike.slice(0, 7);
  try { return checkMonth(month); } catch { return null; }
}

// ---- Run-rate baseline -----------------------------------------------------------------------------

// Average monthly revenue over the `count` months immediately before (and including) asOfMonth, taken
// from the historical series. Missing months count as 0, same convention as the rolling forecast.
function runRateBaseline(historicalRevenue, asOfMonth, count, warnings) {
  const months = monthsBetween(addMonths(asOfMonth, -(count - 1)), asOfMonth);
  const known = months.filter((month) => has(historicalRevenue, month));
  if (!known.length) {
    warnings.push('No historical revenue in the look-back window, so the run-rate is 0');
    return 0;
  }
  if (known.length < months.length) warnings.push('Some months in the look-back window had no revenue booked (counted as 0)');
  return months.reduce((sum, month) => sum + num(historicalRevenue[month]), 0) / months.length;
}

// Annual growthPct compounded per month ahead of asOfMonth; growthPct 0 keeps the baseline flat.
const grownRunRate = (baseline, growthPct, monthsAhead) => baseline * (1 + growthPct / 100) ** (monthsAhead / 12);

// ---- Collections -------------------------------------------------------------------------------------

// Probability this invoice's balance is actually collected. Overdue invoices use the same day-bucket
// risk share the collections queue uses (1 - risk = chance of collecting). An invoice not yet due uses
// the customer's credit score, if known, to shade a base confidence down a little for risky customers.
function collectionProbability(daysOverdue, score) {
  if (daysOverdue > 0) return Math.round((1 - daysFactor(daysOverdue)) * 1000) / 1000;
  if (score === null || score === undefined) return NO_SCORE_PROBABILITY;
  const clamped = Math.max(0, Math.min(100, num(score)));
  return Math.round((NOT_YET_DUE_BASE - (1 - clamped / 100) * NOT_YET_DUE_RISK_SPAN) * 1000) / 1000;
}

function normaliseInvoice(raw, index) {
  const balance = num(raw && raw.balance);
  if (!(balance > 0)) fail(`Invoice ${index + 1}: balance must be greater than 0`);
  const dueDate = raw && raw.dueDate;
  if (!DATE.test(String(dueDate || '').slice(0, 10))) fail(`Invoice ${index + 1}: dueDate must be YYYY-MM-DD`);
  const score = raw && raw.score !== undefined && raw.score !== null ? num(raw.score) : null;
  return { id: raw.id ?? null, balance, dueDate: String(dueDate).slice(0, 10), score };
}

// Buckets each open invoice's expected collection into a forecast month: its own due month, pulled
// forward to the first forecast month when it is already overdue (money owed does not wait for a
// scheduled due month that has passed), and dropped (with a warning) when its due month is beyond
// the forecast horizon.
function projectCollections(openInvoices, asOfDay, firstMonth, lastMonth, warnings) {
  const byMonth = {};
  let droppedBeyondHorizon = 0;
  (openInvoices || []).forEach((raw, index) => {
    const invoice = normaliseInvoice(raw, index);
    const dueDay = toDay(invoice.dueDate);
    const daysOverdue = dueDay === null ? 0 : asOfDay - dueDay;
    let month = toMonth(invoice.dueDate);
    if (daysOverdue > 0 || !month || month < firstMonth) month = firstMonth;
    if (month > lastMonth) { droppedBeyondHorizon += 1; return; }
    const probability = collectionProbability(daysOverdue, invoice.score);
    const expected = money(invoice.balance * probability);
    const bucket = byMonth[month] || { balance: 0, expected: 0 };
    bucket.balance = money(bucket.balance + invoice.balance);
    bucket.expected = money(bucket.expected + expected);
    byMonth[month] = bucket;
  });
  if (droppedBeyondHorizon > 0) {
    warnings.push(`${droppedBeyondHorizon} open invoice(s) fall due after the forecast horizon and were left out of projected collections`);
  }
  return byMonth;
}

// ---- Main ------------------------------------------------------------------------------------------

function normaliseForecastInput(raw) {
  const input = raw || {};
  const asOfMonth = checkMonth(input.asOfMonth, 'as_of month');
  const asOfDay = toDay(input.asOf);
  if (asOfDay === null) fail('as_of must be YYYY-MM-DD');
  const horizonMonths = wholeNumber(input.horizonMonths, 12, 1, MAX_HORIZON, 'The horizon');
  const runRateMonths = wholeNumber(input.runRateMonths, 3, 1, 24, 'Run-rate months');
  const growthPct = input.growthPct === undefined || input.growthPct === null ? 0 : Number(input.growthPct);
  if (!Number.isFinite(growthPct) || growthPct < -100 || growthPct > 1000) fail('Growth % must be from -100 to 1000');
  return {
    asOfMonth, asOfDay, horizonMonths, runRateMonths, growthPct,
    historicalRevenue: input.historicalRevenue || {},
    scheduledRevenue: input.scheduledRevenue || {},
    openInvoices: input.openInvoices || [],
  };
}

/**
 * input: { asOfMonth: 'YYYY-MM', asOf: 'YYYY-MM-DD', horizonMonths, runRateMonths, growthPct,
 *   historicalRevenue: {month: amount} (closed, up to and including asOfMonth),
 *   scheduledRevenue: {month: amount} (contracted/deferred revenue for future months),
 *   openInvoices: [{ id, balance, dueDate, score }] (open AR, score 0-100 or null) }
 */
function buildRevenueForecast(raw) {
  const input = normaliseForecastInput(raw);
  const warnings = [];
  const firstMonth = addMonths(input.asOfMonth, 1);
  const lastMonth = addMonths(input.asOfMonth, input.horizonMonths);
  const months = monthsBetween(firstMonth, lastMonth);

  const baseline = runRateBaseline(input.historicalRevenue, input.asOfMonth, input.runRateMonths, warnings);
  if (!Object.keys(input.scheduledRevenue).length) warnings.push('No scheduled/contracted revenue found; the forecast is run-rate only');

  const collections = projectCollections(input.openInvoices, input.asOfDay, firstMonth, lastMonth, warnings);

  const rows = months.map((month, index) => {
    const scheduledAmount = money(num(input.scheduledRevenue[month]));
    const runRateAmount = money(grownRunRate(baseline, input.growthPct, index + 1));
    const forecastAmount = money(scheduledAmount + runRateAmount);
    const bucket = collections[month] || { balance: 0, expected: 0 };
    const collectionRate = bucket.balance > 0 ? Math.round((bucket.expected / bucket.balance) * 1000) / 1000 : null;
    return {
      month, scheduledAmount, runRateAmount, forecastAmount,
      openBalanceDue: bucket.balance, projectedCollections: bucket.expected, collectionRate,
    };
  });

  const totals = rows.reduce((sum, row) => ({
    scheduledAmount: money(sum.scheduledAmount + row.scheduledAmount),
    runRateAmount: money(sum.runRateAmount + row.runRateAmount),
    forecastAmount: money(sum.forecastAmount + row.forecastAmount),
    projectedCollections: money(sum.projectedCollections + row.projectedCollections),
  }), { scheduledAmount: 0, runRateAmount: 0, forecastAmount: 0, projectedCollections: 0 });

  return { asOfMonth: input.asOfMonth, firstMonth, lastMonth, runRateBaseline: money(baseline), months: rows, totals, warnings };
}

module.exports = {
  MAX_HORIZON,
  runRateBaseline,
  collectionProbability,
  projectCollections,
  buildRevenueForecast,
};
