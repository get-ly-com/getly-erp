import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  blankYear, buildReport, changedRows, currentPeriod, gridFrom, parseAmount, showAmount, setPeriod, setYearTotal, splitEvenly, statusOf, sumMonths, toPeriods
} from '@/lib/salesTargets';
import type { YearData } from '@/lib/salesTargets';

const settings = { default_period: 'month' as const, on_track_pct: 90, at_risk_pct: 60 };
const year = (over: Partial<YearData> = {}): YearData => ({
  year: 2026, today: '2026-06-15', currency: 'USD', scope: 'team', can_edit: true, settings,
  people: [{ user_id: 'a', email: 'a@x.com', member: true }, { user_id: 'b', email: 'b@x.com', member: true }, { user_id: 'c', email: null, member: false }],
  targets: [], actuals: [], unassigned: { count: 0, amount: 0, invoices: [] }, ...over
});

test('an even split keeps every cent', () => {
  assert.deepEqual(splitEvenly(100, 3), [33.33, 33.33, 33.34]);
  for (const total of [0, 0.01, 1, 99.99, 100000, 1234567.89]) {
    assert.equal(sumMonths(setYearTotal(total)), total);
  }
});

test('a year total fills the months, and quarters add up to it', () => {
  const months = setYearTotal(120000);
  assert.deepEqual(toPeriods(months, 'quarter'), [30000, 30000, 30000, 30000]);
  assert.deepEqual(toPeriods(months, 'year'), [120000]);
});

test('changing one quarter leaves the other months alone', () => {
  const months = setPeriod(setYearTotal(1200), 'quarter', 1, 900);
  assert.deepEqual(months, [100, 100, 100, 300, 300, 300, 100, 100, 100, 100, 100, 100]);
  assert.deepEqual(setPeriod(months, 'quarter', 1, null).slice(3, 6), [null, null, null]);
});

test('blank stays blank and is not zero', () => {
  assert.deepEqual(toPeriods(blankYear(), 'quarter'), [null, null, null, null]);
  assert.equal(parseAmount(''), null);
  assert.equal(parseAmount('0'), 0);
  assert.equal(parseAmount('12,500.50'), 12500.5);
  assert.equal(parseAmount('-1'), undefined);
  assert.equal(parseAmount('abc'), undefined);
});

test('an amount that could mean two things is refused, and what is shown can be typed back', () => {
  for (const text of ['1500,50', '1.500,50', '1.500', '12,34', '1e5', '0x10', '1000000000000']) assert.equal(parseAmount(text), undefined, text);
  for (const value of [0, 0.5, 1500, 8333.33, 1234567.89]) assert.equal(parseAmount(showAmount(value)), value);
  assert.equal(parseAmount(' 12 500 '), 12500);
  assert.equal(showAmount(null), '');
});

test('saving sends only the rows that changed', () => {
  const data = year({ targets: [{ user_id: 'a', month: 1, amount: 100 }, { user_id: 'c', month: 1, amount: 50 }] });
  const grid = gridFrom(data);
  assert.deepEqual(changedRows(data, grid), []);
  assert.deepEqual(changedRows(data, { ...grid, b: setYearTotal(1200) }), [{ user_id: 'b', months: setYearTotal(1200) }]);
  const { c: _left, ...rest } = grid;
  assert.deepEqual(changedRows(data, rest), [{ user_id: 'c', months: blankYear() }]);
});

test('status uses the two percentages, and a hit target is always on track', () => {
  assert.equal(statusOf(90, 100, 100, settings), 'on_track');
  assert.equal(statusOf(89, 100, 100, settings), 'at_risk');
  assert.equal(statusOf(59, 100, 100, settings), 'behind');
  assert.equal(statusOf(0, 100, 0, settings), 'upcoming');
  assert.equal(statusOf(100, 100, 0, settings), 'on_track');
  assert.equal(statusOf(50, 0, 0, settings), 'no_target');
});

test('a month in progress is judged on the days gone, not the whole month', () => {
  const data = year({ targets: [{ user_id: 'a', month: 6, amount: 1000 }], actuals: [{ user_id: 'a', month: 6, paid: 300, forecast: 200, invoices: 2 }] });
  const june = buildReport(data, 'month').people[0].cells[5];
  assert.equal(june.pct, 50);
  assert.equal(june.status, 'on_track'); // 15 of 30 days gone, half the target in
  assert.equal(buildReport({ ...data, today: '2026-07-01' }, 'month').people[0].cells[5].status, 'behind');
});

test('the report lists people with a target or a sale, and adds up the team', () => {
  const data = year({
    targets: [{ user_id: 'a', month: 1, amount: 1000 }],
    actuals: [{ user_id: 'a', month: 1, paid: 400, forecast: 100, invoices: 1 }, { user_id: 'c', month: 2, paid: 50, forecast: 0, invoices: 1 }]
  });
  const { team, people } = buildReport(data, 'quarter');
  assert.deepEqual(people.map(({ name }) => name), ['a@x.com', 'Former member']);
  assert.deepEqual([team.year.target, team.year.paid, team.year.forecast, team.year.total], [1000, 450, 100, 550]);
});

test("the company's own target wins over adding people up, month by month", () => {
  const data = year({ targets: [{ user_id: null, month: 1, amount: 5000 }, { user_id: 'a', month: 1, amount: 1000 }, { user_id: 'a', month: 2, amount: 1000 }] });
  assert.equal(buildReport(data, 'year').team.year.target, 6000);
  assert.equal(buildReport(data, 'year').hasCompanyTarget, true);
  assert.equal(buildReport(year(), 'year').hasCompanyTarget, false);
});

test('the grid and the current period', () => {
  const data = year({ targets: [{ user_id: 'a', month: 3, amount: 10 }] });
  assert.equal(gridFrom(data).a[2], 10);
  assert.deepEqual(gridFrom(data)[''], blankYear());
  assert.equal(currentPeriod(data, 'quarter'), 1);
  assert.equal(currentPeriod({ ...data, year: 2025 }, 'month'), null);
});
