// Tests for portfolio-calc.js (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./portfolio-calc');

// ---------------------------------------------------------------- parseYear / parseMonth

test('parseYear accepts a sane year and rejects nonsense', () => {
  assert.equal(calc.parseYear('2026'), 2026);
  assert.equal(calc.parseYear(undefined), null);
  assert.equal(calc.parseYear(''), null);
  assert.throws(() => calc.parseYear(1999), { status: 400 });
  assert.throws(() => calc.parseYear('abc'), { status: 400 });
});

test('parseMonth accepts 1 through 12 and rejects out of range', () => {
  assert.equal(calc.parseMonth('7'), 7);
  assert.equal(calc.parseMonth(undefined), null);
  assert.throws(() => calc.parseMonth(0), { status: 400 });
  assert.throws(() => calc.parseMonth(13), { status: 400 });
});

// ---------------------------------------------------------------- calendar

test('daysInMonth and weeksInMonth are calendar-accurate, leap year included', () => {
  assert.equal(calc.daysInMonth(2026, 2), 28);
  assert.equal(calc.daysInMonth(2024, 2), 29); // leap year
  assert.equal(calc.daysInMonth(2026, 1), 31);
  assert.equal(calc.weeksInMonth(2026, 1), 4.43); // 31 / 7
});

// ---------------------------------------------------------------- buildUtilizationRow

test('computes available hours from weekly_hours and the calendar month', () => {
  const row = calc.buildUtilizationRow({
    user_id: 'u1', year: 2026, month: 1,
    hours_billable: 100, hours_internal: 20, hours_unbilled: 10,
    billed_revenue: 15000, weekly_hours: 40
  });
  // weeksInMonth(2026,1) rounds 31/7 to 4.43 first, then 40 * 4.43 = 177.2
  assert.equal(row.total_hours_available, 177.2);
  assert.equal(row.hours_billable, 100);
  assert.equal(row.utilization_percentage, round1(100 / 177.2 * 100));
  assert.equal(row.revenue_per_hour, 150); // 15000 / 100
});

function round1(value) { return Math.round(value * 10) / 10; }

test('a person with no people row (no weekly_hours) gets a null availability baseline, not zero', () => {
  const row = calc.buildUtilizationRow({
    user_id: 'u2', year: 2026, month: 3,
    hours_billable: 50, hours_internal: 0, hours_unbilled: 0,
    billed_revenue: 0, weekly_hours: null
  });
  assert.equal(row.total_hours_available, null);
  assert.equal(row.utilization_percentage, null);
  assert.equal(row.revenue_per_hour, 0); // hours were logged, just none of them billed anything yet
});

test('zero billable hours never divides by zero for revenue_per_hour', () => {
  const row = calc.buildUtilizationRow({
    user_id: 'u3', year: 2026, month: 5,
    hours_billable: 0, hours_internal: 5, hours_unbilled: 0,
    billed_revenue: 0, weekly_hours: 40
  });
  assert.equal(row.revenue_per_hour, null);
  assert.equal(row.utilization_percentage, 0);
});

test('buildUtilizationReport maps every raw row independently', () => {
  const rows = calc.buildUtilizationReport([
    { user_id: 'a', year: 2026, month: 1, hours_billable: 10, hours_internal: 0, hours_unbilled: 0, billed_revenue: 1000, weekly_hours: 40 },
    { user_id: 'b', year: 2026, month: 1, hours_billable: 5, hours_internal: 0, hours_unbilled: 0, billed_revenue: 500, weekly_hours: 20 }
  ]);
  assert.equal(rows.length, 2);
  assert.equal(rows[0].user_id, 'a');
  assert.equal(rows[1].user_id, 'b');
});

// ---------------------------------------------------------------- statusHealth / buildProfitability

test('statusHealth: negative margin is at_risk, thin margin is watch, healthy margin is on_track', () => {
  assert.equal(calc.statusHealth(-5), calc.STATUS_AT_RISK);
  assert.equal(calc.statusHealth(0), calc.STATUS_WATCH);
  assert.equal(calc.statusHealth(9.9), calc.STATUS_WATCH);
  assert.equal(calc.statusHealth(10), calc.STATUS_ON_TRACK);
  assert.equal(calc.statusHealth(40), calc.STATUS_ON_TRACK);
  assert.equal(calc.statusHealth(null), calc.STATUS_WATCH); // no revenue yet: watch, not a false "on track"
});

test('buildProfitability combines time and milestone revenue, and never invents overhead', () => {
  const report = calc.buildProfitability({
    project_id: 'p1', time_revenue: 8000, milestone_revenue: 2000,
    labor_cost: 6000, material_cost: 1000, billable_hours: 80, total_hours: 100
  });
  assert.equal(report.total_revenue, 10000);
  assert.equal(report.total_labor_cost, 6000);
  assert.equal(report.total_material_cost, 1000);
  assert.equal(report.total_overhead, 0);
  assert.equal(report.gross_profit, 3000); // 10000 - 6000 - 1000 - 0
  assert.equal(report.profit_margin_percentage, 30);
  assert.equal(report.utilization_rate_percentage, 80);
  assert.equal(report.status_health, calc.STATUS_ON_TRACK);
});

test('buildProfitability with zero revenue gives a null margin and a watch status, not a divide-by-zero', () => {
  const report = calc.buildProfitability({
    project_id: 'p2', time_revenue: 0, milestone_revenue: 0,
    labor_cost: 500, material_cost: 0, billable_hours: 0, total_hours: 0
  });
  assert.equal(report.total_revenue, 0);
  assert.equal(report.gross_profit, -500);
  assert.equal(report.profit_margin_percentage, null);
  assert.equal(report.utilization_rate_percentage, null);
  assert.equal(report.status_health, calc.STATUS_WATCH);
});

test('buildProfitability marks a losing project at_risk', () => {
  const report = calc.buildProfitability({
    project_id: 'p3', time_revenue: 1000, milestone_revenue: 0,
    labor_cost: 1500, material_cost: 0, billable_hours: 10, total_hours: 10
  });
  assert.ok(report.gross_profit < 0);
  assert.equal(report.status_health, calc.STATUS_AT_RISK);
});
