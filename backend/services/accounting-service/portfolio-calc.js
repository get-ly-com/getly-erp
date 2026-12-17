// Portfolio management: resource utilization and project profitability. Pure functions, rules only,
// no model calls. Closes gap register category 37 "Portfolio Management" by porting the two genuinely
// missing reports out of the retired workspace.* draft schema (workspace.resource_utilization,
// workspace.project_profitability) into the real, wired projects.* system -- narrow and additive.
//
// Split on purpose: the SQL side (portfolio.js, migration 6431) only aggregates raw numbers from
// projects.time_entries / projects.people / projects.milestones / accounting.purchase_orders. Every
// derived figure (hours_available, utilization %, gross profit, margin %, status_health) is computed
// here instead, so the business rule is one small, tested, pure function instead of logic buried in SQL.

const MIN_YEAR = 2000;
const MAX_YEAR = 2100;
const MIN_MONTH = 1;
const MAX_MONTH = 12;
const DAYS_PER_WEEK = 7;

const STATUS_AT_RISK = 'at_risk';
const STATUS_WATCH = 'watch';
const STATUS_ON_TRACK = 'on_track';
const MARGIN_WATCH_THRESHOLD_PCT = 10;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const round1 = (value) => Math.round(value * 10) / 10;
const round2 = (value) => Math.round(value * 100) / 100;

// ---------------------------------------------------------------- validation

const parseYear = (value) => {
  if (value === undefined || value === null || value === '') return null;
  const year = Number(value);
  if (!Number.isInteger(year) || year < MIN_YEAR || year > MAX_YEAR) {
    throw badRequest(`year must be a whole number between ${MIN_YEAR} and ${MAX_YEAR}`);
  }
  return year;
};

const parseMonth = (value) => {
  if (value === undefined || value === null || value === '') return null;
  const month = Number(value);
  if (!Number.isInteger(month) || month < MIN_MONTH || month > MAX_MONTH) {
    throw badRequest('month must be a whole number from 1 to 12');
  }
  return month;
};

// ---------------------------------------------------------------- calendar

// Calendar days in a given month (1-12), used to turn a weekly hours figure into a monthly one.
const daysInMonth = (year, month) => new Date(year, month, 0).getDate();

const weeksInMonth = (year, month) => round2(daysInMonth(year, month) / DAYS_PER_WEEK);

// ---------------------------------------------------------------- resource utilization

// raw: { user_id, year, month, hours_billable, hours_internal, hours_unbilled, billed_revenue, weekly_hours }
// -- all but weekly_hours are sums of projects.time_entries.hours for that user/year/month; weekly_hours
// comes from projects.people (nullable: a person without a people row has no available-hours baseline).
const buildUtilizationRow = (raw) => {
  const hoursBillable = Number(raw.hours_billable) || 0;
  const hoursInternal = Number(raw.hours_internal) || 0;
  const hoursUnbilled = Number(raw.hours_unbilled) || 0;
  const billedRevenue = Number(raw.billed_revenue) || 0;
  const weeklyHours = raw.weekly_hours === null || raw.weekly_hours === undefined ? null : Number(raw.weekly_hours);

  const hoursAvailable = weeklyHours === null ? null : round1(weeklyHours * weeksInMonth(raw.year, raw.month));
  const utilizationPercentage = hoursAvailable ? round1((hoursBillable / hoursAvailable) * 100) : null;
  const revenuePerHour = hoursBillable > 0 ? round2(billedRevenue / hoursBillable) : null;

  return {
    user_id: raw.user_id,
    year: raw.year,
    month: raw.month,
    total_hours_available: hoursAvailable,
    hours_billable: round1(hoursBillable),
    hours_internal: round1(hoursInternal),
    hours_unbilled: round1(hoursUnbilled),
    utilization_percentage: utilizationPercentage,
    revenue_per_hour: revenuePerHour
  };
};

const buildUtilizationReport = (rawRows) => (rawRows || []).map(buildUtilizationRow);

// ---------------------------------------------------------------- project profitability

// Deterministic health rule, not AI/ML: a losing project is at risk, a thin margin is worth watching,
// and anything else (including a project with no revenue recorded yet) is on track by default.
const statusHealth = (marginPct) => {
  if (marginPct === null) return STATUS_WATCH;
  if (marginPct < 0) return STATUS_AT_RISK;
  if (marginPct < MARGIN_WATCH_THRESHOLD_PCT) return STATUS_WATCH;
  return STATUS_ON_TRACK;
};

// raw: { project_id, time_revenue, milestone_revenue, labor_cost, material_cost, billable_hours, total_hours }
// time_revenue: billable projects.time_entries (hours * rate). milestone_revenue: reached
// projects.milestones.amount. labor_cost: time_entries.hours * projects.people.cost_rate. material_cost:
// accounting.purchase_orders.amount for this project (approved or billed only). No data source for
// overhead exists in projects.* today, so total_overhead stays at 0 rather than being invented.
const buildProfitability = (raw) => {
  const timeRevenue = Number(raw.time_revenue) || 0;
  const milestoneRevenue = Number(raw.milestone_revenue) || 0;
  const laborCost = Number(raw.labor_cost) || 0;
  const materialCost = Number(raw.material_cost) || 0;
  const overhead = 0;
  const billableHours = Number(raw.billable_hours) || 0;
  const totalHours = Number(raw.total_hours) || 0;

  const totalRevenue = round2(timeRevenue + milestoneRevenue);
  const totalLaborCost = round2(laborCost);
  const totalMaterialCost = round2(materialCost);
  const grossProfit = round2(totalRevenue - totalLaborCost - totalMaterialCost - overhead);
  const profitMarginPercentage = totalRevenue > 0 ? round1((grossProfit / totalRevenue) * 100) : null;
  const utilizationRatePercentage = totalHours > 0 ? round1((billableHours / totalHours) * 100) : null;

  return {
    project_id: raw.project_id,
    total_revenue: totalRevenue,
    total_labor_cost: totalLaborCost,
    total_material_cost: totalMaterialCost,
    total_overhead: overhead,
    gross_profit: grossProfit,
    profit_margin_percentage: profitMarginPercentage,
    utilization_rate_percentage: utilizationRatePercentage,
    status_health: statusHealth(profitMarginPercentage)
  };
};

module.exports = {
  MIN_YEAR,
  MAX_YEAR,
  STATUS_AT_RISK,
  STATUS_WATCH,
  STATUS_ON_TRACK,
  MARGIN_WATCH_THRESHOLD_PCT,
  badRequest,
  parseYear,
  parseMonth,
  daysInMonth,
  weeksInMonth,
  buildUtilizationRow,
  buildUtilizationReport,
  statusHealth,
  buildProfitability
};
