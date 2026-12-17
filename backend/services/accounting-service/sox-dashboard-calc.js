// SOX analytics dashboard: pure aggregation over already-loaded controls and test runs (no database).
// Nothing here is stored — the route file (./sox-dashboard.js) loads compliance.sox_controls and
// compliance.sox_test_runs and calls buildDashboard with plain rows.
//
// NOTE: compliance.sox_controls has no risk-rating column, so "by risk rating" is not available.
// We group by process (the closest thing to a category) and by control_type instead, and say so
// in the response under `notes`.

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

const isIsoDate = (value) => ISO_DATE.test(value || '') && !Number.isNaN(Date.parse(`${value}T00:00:00Z`));

const assertPeriod = (period = {}) => {
  if (!isIsoDate(period.start) || !isIsoDate(period.end)) throw new Error('period start and end must be YYYY-MM-DD');
  if (period.end < period.start) throw new Error('period end must be on or after period start');
};

// How long a control can go without a test before it counts as overdue, by frequency.
// per_event has no fixed cadence, so it is only overdue when it has never been tested.
const OVERDUE_DAYS = {
  daily: 3,
  weekly: 14,
  monthly: 45,
  quarterly: 135,
  annually: 450,
};

const daysBetween = (fromIso, toIso) => Math.floor(
  (Date.parse(`${toIso}T00:00:00Z`) - Date.parse(`${fromIso}T00:00:00Z`)) / 86400000,
);

const addDays = (iso, days) => new Date(Date.parse(`${iso}T00:00:00Z`) + days * 86400000).toISOString().slice(0, 10);

const dateOnly = (value) => (value ? String(value).slice(0, 10) : null);

// One row per control: its latest run (by tested_at) and every run within the given period.
const summarizeRuns = (controls, runs, period) => {
  const byControl = new Map(controls.map((control) => [control.id, { control, latest: null, inPeriod: [] }]));
  const sorted = [...runs].sort((a, b) => (a.tested_at < b.tested_at ? 1 : -1)); // newest first
  for (const run of sorted) {
    const entry = byControl.get(run.control_id);
    if (!entry) continue; // run for a control outside this tenant's current list
    if (!entry.latest) entry.latest = run;
    const testedDate = dateOnly(run.tested_at);
    if (testedDate && testedDate >= period.start && testedDate <= period.end) entry.inPeriod.push(run);
  }
  return byControl;
};

const isOverdue = (control, latestRun, today) => {
  const lastTested = latestRun ? dateOnly(latestRun.tested_at) : null;
  if (control.frequency === 'per_event') return !lastTested;
  const threshold = OVERDUE_DAYS[control.frequency];
  if (threshold === undefined) return !lastTested; // unknown frequency: only flag if never tested
  const baseline = lastTested || dateOnly(control.created_at);
  if (!baseline) return true;
  return daysBetween(baseline, today) > threshold;
};

const passRate = (runList) => {
  if (!runList.length) return null;
  const passed = runList.filter((run) => run.result === 'pass').length;
  return Math.round((passed / runList.length) * 1000) / 10; // one decimal place
};

const groupBy = (controls, byControl, key) => {
  const groups = new Map();
  for (const control of controls) {
    const groupKey = control[key] || 'unassigned';
    if (!groups.has(groupKey)) groups.set(groupKey, { key: groupKey, controls: [], latestRuns: [] });
    const group = groups.get(groupKey);
    group.controls.push(control);
    const latest = byControl.get(control.id)?.latest;
    if (latest) group.latestRuns.push(latest);
  }
  return [...groups.values()]
    .map((group) => ({
      [key]: group.key,
      totalControls: group.controls.length,
      testedControls: group.latestRuns.length,
      passRate: passRate(group.latestRuns),
    }))
    .sort((a, b) => String(a[key]).localeCompare(String(b[key])));
};

// Trend: pass rate for the given period against the immediately preceding period of equal length.
const buildTrend = (runs, period) => {
  const lengthDays = daysBetween(period.start, period.end);
  const previousEnd = addDays(period.start, -1);
  const previousStart = addDays(previousEnd, -lengthDays);

  const inRange = (run, start, end) => {
    const tested = dateOnly(run.tested_at);
    return tested && tested >= start && tested <= end;
  };

  const currentRuns = runs.filter((run) => inRange(run, period.start, period.end));
  const previousRuns = runs.filter((run) => inRange(run, previousStart, previousEnd));
  const currentRate = passRate(currentRuns);
  const previousRate = passRate(previousRuns);

  let direction = 'insufficient_data';
  if (currentRate !== null && previousRate !== null) {
    if (currentRate > previousRate) direction = 'improving';
    else if (currentRate < previousRate) direction = 'worsening';
    else direction = 'stable';
  }

  return {
    currentPeriod: { start: period.start, end: period.end, passRate: currentRate, testRuns: currentRuns.length },
    previousPeriod: { start: previousStart, end: previousEnd, passRate: previousRate, testRuns: previousRuns.length },
    direction,
  };
};

// controls: rows from compliance.sox_controls (id, code, name, process, control_type, frequency,
//   owner_role, owner_name, status, created_at).
// runs: rows from compliance.sox_test_runs (id, control_id, result, tested_at), any period, used both
//   for the requested period and for the trailing trend window.
// period: { start, end } ISO dates the dashboard is run for.
// today: ISO date used to judge overdue controls; defaults to the period end.
const buildDashboard = ({ controls = [], runs = [], period, today }) => {
  assertPeriod(period);
  const asOf = today || period.end;
  if (!isIsoDate(asOf)) throw new Error('today must be YYYY-MM-DD');

  const activeControls = controls.filter((control) => control.status !== 'inactive');
  const byControl = summarizeRuns(activeControls, runs, period);

  const testedThisPeriod = activeControls.filter((control) => byControl.get(control.id).inPeriod.length > 0);
  const overdue = activeControls.filter(
    (control) => isOverdue(control, byControl.get(control.id).latest, asOf),
  );

  const periodRuns = [...byControl.values()].flatMap((entry) => entry.inPeriod);
  const latestRuns = [...byControl.values()].map((entry) => entry.latest).filter(Boolean);

  return {
    period,
    totals: {
      totalControls: controls.length,
      activeControls: activeControls.length,
      testedThisPeriod: testedThisPeriod.length,
      overdueCount: overdue.length,
    },
    passFail: {
      currentHealth: { passRate: passRate(latestRuns), controlsWithAResult: latestRuns.length },
      thisPeriod: { passRate: passRate(periodRuns), testRuns: periodRuns.length },
    },
    byCategory: groupBy(activeControls, byControl, 'process'),
    byControlType: groupBy(activeControls, byControl, 'control_type'),
    trend: buildTrend(runs, period),
    overdueControls: overdue
      .map((control) => ({
        code: control.code,
        name: control.name,
        ownerRole: control.owner_role,
        ownerName: control.owner_name,
        frequency: control.frequency,
        lastTestedAt: byControl.get(control.id).latest ? byControl.get(control.id).latest.tested_at : null,
      }))
      .sort((a, b) => a.code.localeCompare(b.code)),
    notes: [
      'Risk rating is not tracked on compliance.sox_controls; byCategory groups by process instead.',
    ],
  };
};

module.exports = {
  OVERDUE_DAYS,
  assertPeriod,
  buildDashboard,
};
