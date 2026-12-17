// Audit log analytics and anomaly detection. Pure functions, no database, no AI/ML of any kind.
//
// Gap register items (category 58, "Audit Logs"):
//   "Audit log analytics AI"      -> dashboards/aggregates over accounting.audit_log (./audit-analytics.js)
//   "Anomaly detection in logs"   -> the two deterministic rules below
//
// Both are built as plain arithmetic thresholds, not machine learning, per this project's convention
// that every "AI"-named gap item is rule-based logic. The rules are deliberately narrow because the
// live audit_log only has ~6 weeks of mostly seeded/test data across a handful of users per tenant
// (see the migration's comment header for the honest caveat on data depth).
//
// Rule 1, volume spike: a user's action count on a day is at least `multiplier` times their own
// trailing calendar-day average over `lookbackDays` prior days, counting silent days as zero so a
// sparse user does not get an inflated (active-days-only) baseline. It only fires once the user has
// been active on at least `minBaselineDays` of those prior days (otherwise a brand new user's very
// first busy day would always look like an "infinite" increase over a baseline of zero), and only
// once the day's own total is at least `minDayActions` (so 1 action growing to 3 is not "anomalous").
//
// Rule 2, off hours: a single action whose timestamp falls outside a 06:00-22:00 UTC window. This is
// the same fixed window `accounting.run_anomaly_scan`'s "odd_hour" journal check already uses elsewhere
// in this codebase. Honest limitation: tenants have no stored timezone, so "off hours" here means UTC
// clock time, not each tenant's actual local business hours - it is a rough heuristic, not a precise one.

const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
const DAY_MS = 24 * 60 * 60 * 1000;

const DEFAULT_OPTIONS = {
  multiplier: 3,
  lookbackDays: 14,
  minBaselineDays: 5,
  minDayActions: 5,
  startHour: 6,
  endHour: 22,
};

const MAX_RANGE_DAYS = 366;
const DEFAULT_RANGE_DAYS = 30;

const fail = (message) => {
  throw new Error(message);
};

const parseDay = (value) => {
  if (!DATE_RE.test(value)) fail(`Dates must be YYYY-MM-DD, got "${value}"`);
  const time = Date.parse(`${value}T00:00:00.000Z`);
  if (Number.isNaN(time)) fail(`"${value}" is not a real date`);
  return time;
};

const formatDay = (timeMs) => new Date(timeMs).toISOString().slice(0, 10);

// Validates and clamps a `from`/`to` date range. Missing dates default to the last `DEFAULT_RANGE_DAYS`
// days ending today (UTC). `today` can be overridden for deterministic tests.
const clampDateRange = (from, to, { maxDays = MAX_RANGE_DAYS, today = formatDay(Date.now()) } = {}) => {
  const toDay = to ? to : today;
  const toTime = parseDay(toDay);
  const fromDay = from ? from : formatDay(toTime - (DEFAULT_RANGE_DAYS - 1) * DAY_MS);
  const fromTime = parseDay(fromDay);
  if (fromTime > toTime) fail('from must be on or before to');
  const spanDays = Math.round((toTime - fromTime) / DAY_MS) + 1;
  if (spanDays > maxDays) fail(`Pick a range of at most ${maxDays} day(s)`);
  return { from: fromDay, to: toDay };
};

// rows: [{ userId, userEmail, day: 'YYYY-MM-DD', actionCount }], one row per user per active day.
// Days with no activity for a user are simply absent (not zero rows) - the baseline sum below treats
// them as zero by dividing by the full lookback window rather than by the count of rows found.
const dailyVolumeAnomalies = (rows, options = {}) => {
  const opts = { ...DEFAULT_OPTIONS, ...options };
  const byUser = new Map();
  for (const row of rows || []) {
    if (!row || !row.userId || !row.day || !Number.isFinite(row.actionCount)) continue;
    if (!byUser.has(row.userId)) byUser.set(row.userId, []);
    byUser.get(row.userId).push(row);
  }

  const findings = [];
  for (const [userId, userRows] of byUser) {
    const sorted = [...userRows].sort((a, b) => (a.day < b.day ? -1 : a.day > b.day ? 1 : 0));
    const byDay = new Map(sorted.map((row) => [row.day, row]));
    for (const current of sorted) {
      if (current.actionCount < opts.minDayActions) continue;
      const dayTime = parseDay(current.day);
      let baselineSum = 0;
      let baselineActiveDays = 0;
      for (let i = 1; i <= opts.lookbackDays; i += 1) {
        const priorDay = formatDay(dayTime - i * DAY_MS);
        const priorRow = byDay.get(priorDay);
        if (priorRow) {
          baselineSum += priorRow.actionCount;
          baselineActiveDays += 1;
        }
      }
      if (baselineActiveDays < opts.minBaselineDays) continue;
      const baselineAvg = baselineSum / opts.lookbackDays;
      if (baselineAvg <= 0) continue;
      if (current.actionCount < opts.multiplier * baselineAvg) continue;
      findings.push({
        userId,
        userEmail: current.userEmail || null,
        day: current.day,
        actionCount: current.actionCount,
        baselineAvg: Math.round(baselineAvg * 100) / 100,
        baselineDays: baselineActiveDays,
        multiplier: opts.multiplier,
      });
    }
  }

  return findings.sort((a, b) => (a.day < b.day ? 1 : a.day > b.day ? -1 : b.actionCount - a.actionCount));
};

// events: [{ id, userId, userEmail, createdAt (ISO timestamp), tableName, action }]
const offHoursEvents = (events, options = {}) => {
  const opts = { ...DEFAULT_OPTIONS, ...options };
  const found = [];
  for (const event of events || []) {
    if (!event || !event.createdAt) continue;
    const time = Date.parse(event.createdAt);
    if (Number.isNaN(time)) continue;
    const hourUtc = new Date(time).getUTCHours();
    if (hourUtc < opts.startHour || hourUtc >= opts.endHour) {
      found.push({ ...event, hourUtc });
    }
  }
  return found;
};

module.exports = {
  DEFAULT_OPTIONS,
  clampDateRange,
  dailyVolumeAnomalies,
  offHoursEvents,
};
