// Tests for the e-invoicing compliance dashboard (pure functions).
const test = require('node:test');
const assert = require('node:assert/strict');
const { parseStuckAfterHours, summarize, DEFAULT_STUCK_HOURS, SEVERITIES } = require('./einvoice-compliance-calc');

const row = (overrides = {}) => ({
  scheme: 'ksef',
  document_number: 'INV-1',
  status: 'queued',
  attempts: 1,
  next_attempt_at: null,
  created_at: '2026-12-14T00:00:00Z',
  hours_waiting: 10,
  severity: 'stuck',
  ...overrides,
});

// ---------- parseStuckAfterHours ----------

test('parseStuckAfterHours defaults to 24 hours when nothing is given', () => {
  assert.equal(parseStuckAfterHours(undefined), DEFAULT_STUCK_HOURS);
  assert.equal(parseStuckAfterHours(null), DEFAULT_STUCK_HOURS);
  assert.equal(parseStuckAfterHours(''), DEFAULT_STUCK_HOURS);
});

test('parseStuckAfterHours accepts whole numbers from 1 to 720', () => {
  assert.equal(parseStuckAfterHours(1), 1);
  assert.equal(parseStuckAfterHours('48'), 48);
  assert.equal(parseStuckAfterHours(720), 720);
});

test('parseStuckAfterHours rejects out-of-range or non-integer values', () => {
  assert.throws(() => parseStuckAfterHours(0), /1 to 720/);
  assert.throws(() => parseStuckAfterHours(721), /1 to 720/);
  assert.throws(() => parseStuckAfterHours(12.5), /1 to 720/);
  assert.throws(() => parseStuckAfterHours('soon'), /1 to 720/);
});

// ---------- summarize ----------

test('no rows gives a clean, empty summary', () => {
  const summary = summarize([], 24);
  assert.equal(summary.checked, 0);
  assert.equal(summary.needsAttention, 0);
  assert.deepEqual(summary.bySchemes, []);
  SEVERITIES.forEach((severity) => assert.equal(summary.counts[severity], 0));
});

test('a missing or non-array row list is treated as empty', () => {
  assert.equal(summarize(undefined, 24).checked, 0);
  assert.equal(summarize('nope', 24).checked, 0);
});

test('rows are shaped to camelCase and keep their severity', () => {
  const summary = summarize([row()], 24);
  const shaped = summary.bySchemes[0].rows[0];
  assert.equal(shaped.documentNumber, 'INV-1');
  assert.equal(shaped.hoursWaiting, 10);
  assert.equal(shaped.severity, 'stuck');
  assert.equal(shaped.severityLabel, 'Stuck, not yet overdue');
});

test('an unrecognised severity from the database falls back to ok, not a crash', () => {
  const summary = summarize([row({ severity: 'mystery' })], 24);
  assert.equal(summary.bySchemes[0].rows[0].severity, 'ok');
  assert.equal(summary.counts.ok, 1);
});

test('counts and needsAttention add up across severities', () => {
  const summary = summarize([
    row({ scheme: 'ksef', severity: 'failed' }),
    row({ scheme: 'fbr_di', severity: 'overdue' }),
    row({ scheme: 'fbr_di', severity: 'stuck' }),
    row({ scheme: 'myinvois', severity: 'ok' }),
  ], 24);
  assert.equal(summary.checked, 4);
  assert.equal(summary.counts.failed, 1);
  assert.equal(summary.counts.overdue, 1);
  assert.equal(summary.counts.stuck, 1);
  assert.equal(summary.counts.ok, 1);
  assert.equal(summary.needsAttention, 3);
});

test('schemes are grouped and ranked by their worst severity, then by how many rows', () => {
  const summary = summarize([
    row({ scheme: 'myinvois', severity: 'ok' }),
    row({ scheme: 'fbr_di', severity: 'stuck' }),
    row({ scheme: 'fbr_di', severity: 'stuck' }),
    row({ scheme: 'ksef', severity: 'failed' }),
  ], 24);
  assert.deepEqual(summary.bySchemes.map((s) => s.scheme), ['ksef', 'fbr_di', 'myinvois']);
  assert.equal(summary.bySchemes[0].worstSeverity, 'failed');
  assert.equal(summary.bySchemes[1].count, 2);
});

test('ties in worst severity and count break on scheme name', () => {
  const summary = summarize([
    row({ scheme: 'myinvois', severity: 'overdue' }),
    row({ scheme: 'fbr_di', severity: 'overdue' }),
  ], 24);
  assert.deepEqual(summary.bySchemes.map((s) => s.scheme), ['fbr_di', 'myinvois']);
});

test('the chosen stuck_after_hours is echoed back on the summary', () => {
  assert.equal(summarize([], 48).stuckAfterHours, 48);
});
