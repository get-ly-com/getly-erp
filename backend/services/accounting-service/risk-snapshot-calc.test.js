// RED then GREEN for risk-snapshot-calc.js. This is the narrow, honest first step toward
// "risk forecasting": grc.risks (and every related risk table, checked live before writing
// this) keeps only the CURRENT score -- no history of how a risk's score changed over time.
// Forecasting a trend from a single point would be fabrication, so instead this computes one
// row of today's aggregate metrics, meant to be stored once a day/week (grc.risk_snapshots,
// migration 6432) so a real trend can be read back starting from whenever this ships -- never
// backfilled or invented for the past.
const test = require('node:test');
const assert = require('node:assert/strict');
const { buildSnapshotRow } = require('./risk-snapshot-calc');

function risk(overrides = {}) {
  return { id: 'r1', status: 'open', residual_score: 6, appetite: null, ...overrides };
}

test('buildSnapshotRow summarizes only open risks into counts and an average score', () => {
  const risks = [
    risk({ residual_score: 20, status: 'open' }),  // critical
    risk({ residual_score: 10, status: 'open' }),  // high
    risk({ residual_score: 1, status: 'closed' })  // closed, excluded
  ];
  const row = buildSnapshotRow(risks, '2026-12-17');
  assert.equal(row.snapshot_date, '2026-12-17');
  assert.equal(row.open_count, 2);
  assert.equal(row.critical_count, 1);
  assert.equal(row.high_count, 1);
  assert.equal(row.avg_residual_score, 15);
});

test('buildSnapshotRow on zero open risks reports zeros, not NaN or a divide-by-zero error', () => {
  const row = buildSnapshotRow([risk({ status: 'closed' })], '2026-12-17');
  assert.equal(row.open_count, 0);
  assert.equal(row.avg_residual_score, 0);
});

test('buildSnapshotRow counts open risks outside appetite', () => {
  const risks = [risk({ appetite: 'outside' }), risk({ appetite: 'within' }), risk({ appetite: null })];
  const row = buildSnapshotRow(risks, '2026-12-17');
  assert.equal(row.outside_appetite_count, 1);
});
