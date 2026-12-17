// RED then GREEN for risk-analytics-calc.js. Pure function, no database -- built from the same
// "risks" array shape grc.risk_register(p_tenant) already returns (see risk-heatmap-calc.test.js
// for the precedent of testing bucketing logic against that shape without a live DB).
const test = require('node:test');
const assert = require('node:assert/strict');
const { buildAnalytics } = require('./risk-analytics-calc');

function risk(overrides = {}) {
  return {
    id: 'r1', ref: 1, title: 'Risk', category: 'operational', status: 'open',
    treatment: 'mitigate', appetite: null,
    inherent_score: 12, residual_score: 6,
    ...overrides
  };
}

test('buildAnalytics on an empty register returns zeroed rollups, not an error', () => {
  const result = buildAnalytics([]);
  assert.equal(result.total, 0);
  assert.equal(result.open, 0);
  assert.deepEqual(result.by_category, []);
  assert.deepEqual(result.by_treatment, []);
  assert.deepEqual(result.by_appetite, []);
  assert.equal(result.point_in_time, true);
});

test('buildAnalytics rolls up by category with counts and average residual score', () => {
  const risks = [
    risk({ category: 'cyber', residual_score: 10 }),
    risk({ category: 'cyber', residual_score: 20 }),
    risk({ category: 'financial', residual_score: 4 })
  ];
  const result = buildAnalytics(risks);
  const cyber = result.by_category.find((c) => c.category === 'cyber');
  assert.equal(cyber.count, 2);
  assert.equal(cyber.avg_residual_score, 15);
  const financial = result.by_category.find((c) => c.category === 'financial');
  assert.equal(financial.count, 1);
  assert.equal(financial.avg_residual_score, 4);
});

test('buildAnalytics rolls up by treatment and by appetite, treating null appetite as its own bucket', () => {
  const risks = [
    risk({ treatment: 'mitigate', appetite: 'outside' }),
    risk({ treatment: 'mitigate', appetite: null }),
    risk({ treatment: 'accept', appetite: 'within' })
  ];
  const result = buildAnalytics(risks);
  const mitigate = result.by_treatment.find((t) => t.treatment === 'mitigate');
  assert.equal(mitigate.count, 2);
  const unset = result.by_appetite.find((a) => a.appetite === 'not_set');
  assert.equal(unset.count, 1);
  const outside = result.by_appetite.find((a) => a.appetite === 'outside');
  assert.equal(outside.count, 1);
});

test('buildAnalytics counts open vs closed and bands by residual score', () => {
  const risks = [
    risk({ status: 'open', residual_score: 16 }),  // critical
    risk({ status: 'open', residual_score: 10 }),  // high
    risk({ status: 'closed', residual_score: 25 }) // closed risks excluded from band_counts
  ];
  const result = buildAnalytics(risks);
  assert.equal(result.total, 3);
  assert.equal(result.open, 2);
  assert.equal(result.closed, 1);
  assert.equal(result.band_counts.critical, 1);
  assert.equal(result.band_counts.high, 1);
});

test('buildAnalytics never fabricates a trend: output carries an explicit honesty flag and no trend field', () => {
  const result = buildAnalytics([risk()]);
  assert.equal(result.point_in_time, true);
  assert.equal('trend' in result, false);
  assert.match(result.note, /point-in-time/i);
});
