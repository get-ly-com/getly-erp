const test = require('node:test');
const assert = require('node:assert/strict');
const {
  DEFAULT_OPTIONS,
  clampDateRange,
  dailyVolumeAnomalies,
  offHoursEvents,
} = require('./audit-analytics-calc');

// ---------- clampDateRange ----------

test('clampDateRange defaults to the last 30 days ending today when nothing is given', () => {
  const today = '2026-12-17';
  const result = clampDateRange(undefined, undefined, { today });
  assert.equal(result.to, today);
  assert.equal(result.from, '2026-11-18');
});

test('clampDateRange keeps a valid explicit range', () => {
  const result = clampDateRange('2026-12-01', '2026-12-10', { today: '2026-12-17' });
  assert.deepEqual(result, { from: '2026-12-01', to: '2026-12-10' });
});

test('clampDateRange rejects a malformed date', () => {
  assert.throws(() => clampDateRange('12-01-2026', '2026-12-10'), /YYYY-MM-DD/);
});

test('clampDateRange rejects from after to', () => {
  assert.throws(() => clampDateRange('2026-12-10', '2026-12-01'), /on or before/);
});

test('clampDateRange rejects a range longer than the maximum', () => {
  assert.throws(() => clampDateRange('2025-01-01', '2026-12-17', { maxDays: 366 }), /at most 366 day/);
});

// ---------- dailyVolumeAnomalies ----------

const row = (userId, day, actionCount, userEmail = `${userId}@example.com`) => ({ userId, userEmail, day, actionCount });

test('dailyVolumeAnomalies does not flag a user with no prior history (cold start)', () => {
  const rows = [row('u1', '2026-12-10', 50)];
  const found = dailyVolumeAnomalies(rows);
  assert.deepEqual(found, []);
});

test('dailyVolumeAnomalies flags a day at or above the multiplier times the trailing baseline', () => {
  // Baseline: 5 active days averaging 10/day over the trailing window -> baseline 10 (assuming a 14 day
  // lookback with 9 silent days counted as zero: (10*5)/14 ~= 3.57). Use explicit lookback to keep the
  // arithmetic simple and exact.
  const rows = [
    row('u1', '2026-12-01', 10),
    row('u1', '2026-12-02', 10),
    row('u1', '2026-12-03', 10),
    row('u1', '2026-12-04', 10),
    row('u1', '2026-12-05', 10),
    row('u1', '2026-12-06', 30), // 30 = 3x a 10-day average of (50/10)=5... see assertion below
  ];
  const found = dailyVolumeAnomalies(rows, { lookbackDays: 5, minBaselineDays: 5, multiplier: 3, minDayActions: 5 });
  assert.equal(found.length, 1);
  assert.equal(found[0].userId, 'u1');
  assert.equal(found[0].day, '2026-12-06');
  assert.equal(found[0].actionCount, 30);
  assert.equal(found[0].baselineAvg, 10); // (10+10+10+10+10)/5
  assert.equal(found[0].baselineDays, 5);
});

test('dailyVolumeAnomalies does not flag a day below the multiplier', () => {
  const rows = [
    row('u1', '2026-12-01', 10),
    row('u1', '2026-12-02', 10),
    row('u1', '2026-12-03', 10),
    row('u1', '2026-12-04', 10),
    row('u1', '2026-12-05', 10),
    row('u1', '2026-12-06', 29), // just under 3x the baseline of 10
  ];
  const found = dailyVolumeAnomalies(rows, { lookbackDays: 5, minBaselineDays: 5, multiplier: 3, minDayActions: 5 });
  assert.deepEqual(found, []);
});

test('dailyVolumeAnomalies requires enough active baseline days before trusting the average', () => {
  const rows = [
    row('u1', '2026-12-01', 10),
    row('u1', '2026-12-02', 10),
    // only 2 active days in the lookback window, below minBaselineDays of 5
    row('u1', '2026-12-06', 1000),
  ];
  const found = dailyVolumeAnomalies(rows, { lookbackDays: 5, minBaselineDays: 5, multiplier: 3, minDayActions: 5 });
  assert.deepEqual(found, []);
});

test('dailyVolumeAnomalies ignores a spike day with too few actions to matter', () => {
  const rows = [
    row('u1', '2026-12-01', 2),
    row('u1', '2026-12-02', 2),
    row('u1', '2026-12-03', 2),
    row('u1', '2026-12-04', 2),
    row('u1', '2026-12-05', 2),
    row('u1', '2026-12-06', 4), // 2x baseline, but still a tiny number of actions
  ];
  const found = dailyVolumeAnomalies(rows, { lookbackDays: 5, minBaselineDays: 5, multiplier: 2, minDayActions: 5 });
  assert.deepEqual(found, []);
});

test('dailyVolumeAnomalies keeps each user independent', () => {
  const rows = [
    row('u1', '2026-12-01', 10), row('u1', '2026-12-02', 10), row('u1', '2026-12-03', 10),
    row('u1', '2026-12-04', 10), row('u1', '2026-12-05', 10), row('u1', '2026-12-06', 40),
    row('u2', '2026-12-01', 10), row('u2', '2026-12-02', 10), row('u2', '2026-12-03', 10),
    row('u2', '2026-12-04', 10), row('u2', '2026-12-05', 10), row('u2', '2026-12-06', 12),
  ];
  const found = dailyVolumeAnomalies(rows, { lookbackDays: 5, minBaselineDays: 5, multiplier: 3, minDayActions: 5 });
  assert.equal(found.length, 1);
  assert.equal(found[0].userId, 'u1');
});

test('dailyVolumeAnomalies sorts findings by day then by action count, most recent and largest first', () => {
  const rows = [
    row('u1', '2026-12-01', 10), row('u1', '2026-12-02', 10), row('u1', '2026-12-03', 10),
    row('u1', '2026-12-04', 10), row('u1', '2026-12-05', 10),
    row('u1', '2026-12-06', 100),
    row('u1', '2026-12-07', 10), row('u1', '2026-12-08', 10), row('u1', '2026-12-09', 10),
    row('u1', '2026-12-10', 10), row('u1', '2026-12-11', 10),
    row('u1', '2026-12-12', 50),
  ];
  const found = dailyVolumeAnomalies(rows, { lookbackDays: 5, minBaselineDays: 5, multiplier: 3, minDayActions: 5 });
  assert.deepEqual(found.map((f) => f.day), ['2026-12-12', '2026-12-06']);
});

// ---------- offHoursEvents ----------

const event = (id, createdAt, overrides = {}) => ({ id, userId: 'u1', userEmail: 'u1@example.com', createdAt, tableName: 'invoices', action: 'update', ...overrides });

test('offHoursEvents flags an action before the business-hours start', () => {
  const found = offHoursEvents([event('a', '2026-12-10T05:59:00.000Z')]);
  assert.equal(found.length, 1);
  assert.equal(found[0].hourUtc, 5);
});

test('offHoursEvents flags an action at or after the business-hours end', () => {
  const found = offHoursEvents([event('a', '2026-12-10T22:00:00.000Z')]);
  assert.equal(found.length, 1);
  assert.equal(found[0].hourUtc, 22);
});

test('offHoursEvents does not flag an action inside business hours, including both edges', () => {
  const found = offHoursEvents([
    event('a', '2026-12-10T06:00:00.000Z'),
    event('b', '2026-12-10T21:59:00.000Z'),
    event('c', '2026-12-10T12:00:00.000Z'),
  ]);
  assert.deepEqual(found, []);
});

test('offHoursEvents honours a custom business-hours window', () => {
  const found = offHoursEvents([event('a', '2026-12-10T07:00:00.000Z')], { startHour: 8, endHour: 20 });
  assert.equal(found.length, 1);
});

test('offHoursEvents skips rows with no parseable timestamp', () => {
  const found = offHoursEvents([event('a', null), event('b', 'not-a-date')]);
  assert.deepEqual(found, []);
});

test('DEFAULT_OPTIONS documents the thresholds used when the caller does not override them', () => {
  assert.equal(DEFAULT_OPTIONS.multiplier, 3);
  assert.equal(DEFAULT_OPTIONS.lookbackDays, 14);
  assert.equal(DEFAULT_OPTIONS.minBaselineDays, 5);
  assert.equal(DEFAULT_OPTIONS.minDayActions, 5);
  assert.equal(DEFAULT_OPTIONS.startHour, 6);
  assert.equal(DEFAULT_OPTIONS.endHour, 22);
});
