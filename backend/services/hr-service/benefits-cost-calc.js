// Pure helpers for benefits cost projections (ERP gap register category 16, "Benefits Management"):
// input validation and pay-frequency conversion only. No database or network calls here, so these
// are fully unit-testable. The actual projection/preview arithmetic over live enrollments lives in
// comp.benefits_cost_projection / comp.benefit_cost_preview (migration 6411) - this module exists so
// benefits-cost.js validates request input the same way every other hr-service route does, and so the
// pay-period label shown alongside a DB-computed per-period amount is derived in one place, not
// duplicated between SQL and JS.
const MIN_MONTHS = 1;
const MAX_MONTHS = 36;
const DEFAULT_MONTHS = 12;

const PERIODS_PER_YEAR = [12, 24, 26, 52];
const DEFAULT_PERIODS_PER_YEAR = 12;
const MAX_DEPENDANTS = 50;

const PERIOD_LABELS = { 12: 'monthly', 24: 'semimonthly', 26: 'biweekly', 52: 'weekly' };

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

function normalizeMonths(value) {
  if (value === undefined || value === null || value === '') return DEFAULT_MONTHS;
  const months = Number(value);
  if (!Number.isInteger(months) || months < MIN_MONTHS || months > MAX_MONTHS) {
    throw badRequest(`months must be a whole number between ${MIN_MONTHS} and ${MAX_MONTHS}`);
  }
  return months;
}

function normalizePeriodsPerYear(value) {
  if (value === undefined || value === null || value === '') return DEFAULT_PERIODS_PER_YEAR;
  const periods = Number(value);
  if (!PERIODS_PER_YEAR.includes(periods)) {
    throw badRequest(`periods_per_year must be one of: ${PERIODS_PER_YEAR.join(', ')}`);
  }
  return periods;
}

function normalizeDependants(value) {
  if (value === undefined || value === null || value === '') return 0;
  const dependants = Number(value);
  if (!Number.isInteger(dependants) || dependants < 0 || dependants > MAX_DEPENDANTS) {
    throw badRequest(`dependants must be a whole number between 0 and ${MAX_DEPENDANTS}`);
  }
  return dependants;
}

function periodLabel(periodsPerYear) {
  return PERIOD_LABELS[periodsPerYear] || null;
}

module.exports = {
  PERIODS_PER_YEAR,
  DEFAULT_MONTHS,
  DEFAULT_PERIODS_PER_YEAR,
  normalizeMonths,
  normalizePeriodsPerYear,
  normalizeDependants,
  periodLabel,
  badRequest,
};
