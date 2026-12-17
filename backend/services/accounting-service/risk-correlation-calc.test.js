// RED then GREEN for risk-correlation-calc.js. This is deliberately NOT a statistical
// correlation (no history exists to correlate against -- see risk-analytics-calc.js and the
// migration note in 6432_risk_snapshots.sql). It is a deterministic co-occurrence grouping:
// risks that share a category, or share a control (from risk_register's per-risk "controls"
// array), grouped together and labeled plainly as shared-category / shared-control, never as
// a computed statistical correlation coefficient.
const test = require('node:test');
const assert = require('node:assert/strict');
const { buildCorrelation } = require('./risk-correlation-calc');

function risk(overrides = {}) {
  return {
    id: 'r1', ref: 1, title: 'Risk', category: 'operational', status: 'open',
    controls: [], ...overrides
  };
}

test('buildCorrelation on an empty register returns empty groups and is labeled as grouping, not statistics', () => {
  const result = buildCorrelation([]);
  assert.deepEqual(result.shared_category, []);
  assert.deepEqual(result.shared_control, []);
  assert.match(result.method, /category|control/i);
  assert.equal(result.statistical, false);
});

test('buildCorrelation groups risks sharing a category, skipping categories with only one risk', () => {
  const risks = [
    risk({ id: 'a', ref: 1, category: 'cyber' }),
    risk({ id: 'b', ref: 2, category: 'cyber' }),
    risk({ id: 'c', ref: 3, category: 'financial' }) // alone in its category
  ];
  const result = buildCorrelation(risks);
  assert.equal(result.shared_category.length, 1);
  assert.equal(result.shared_category[0].category, 'cyber');
  assert.equal(result.shared_category[0].risk_ids.length, 2);
});

test('buildCorrelation groups risks sharing a control, skipping controls with only one risk attached', () => {
  const risks = [
    risk({ id: 'a', ref: 1, controls: [{ control_id: 'ctl-1', ref: 'C1', title: 'MFA' }] }),
    risk({ id: 'b', ref: 2, controls: [{ control_id: 'ctl-1', ref: 'C1', title: 'MFA' }] }),
    risk({ id: 'c', ref: 3, controls: [{ control_id: 'ctl-2', ref: 'C2', title: 'Backups' }] })
  ];
  const result = buildCorrelation(risks);
  assert.equal(result.shared_control.length, 1);
  assert.equal(result.shared_control[0].control_id, 'ctl-1');
  assert.equal(result.shared_control[0].risk_ids.length, 2);
});

test('buildCorrelation ignores risks with no controls when grouping by control', () => {
  const risks = [risk({ id: 'a', controls: [] }), risk({ id: 'b', controls: null })];
  const result = buildCorrelation(risks);
  assert.deepEqual(result.shared_control, []);
});
