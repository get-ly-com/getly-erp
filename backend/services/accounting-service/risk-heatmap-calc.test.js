const test = require('node:test');
const assert = require('node:assert/strict');
const { RiskHeatmapError, validateQuery, riskBand, buildHeatmap } = require('./risk-heatmap-calc');

function risk(overrides = {}) {
  return {
    id: 'r1',
    ref: 1,
    title: 'Some risk',
    category: 'operational',
    status: 'open',
    inherent_likelihood: 3,
    inherent_impact: 3,
    inherent_score: 9,
    residual_likelihood: 2,
    residual_impact: 2,
    residual_score: 4,
    ...overrides
  };
}

test('validateQuery defaults to residual basis and open status', () => {
  assert.deepEqual(validateQuery({}), { basis: 'residual', status: 'open' });
});

test('validateQuery accepts inherent basis and all/closed status', () => {
  assert.deepEqual(validateQuery({ basis: 'inherent', status: 'all' }), { basis: 'inherent', status: 'all' });
  assert.deepEqual(validateQuery({ status: 'closed' }), { basis: 'residual', status: 'closed' });
});

test('validateQuery rejects an unknown basis', () => {
  assert.throws(() => validateQuery({ basis: 'bogus' }), RiskHeatmapError);
});

test('validateQuery rejects an unknown status', () => {
  assert.throws(() => validateQuery({ status: 'bogus' }), RiskHeatmapError);
});

test('riskBand mirrors grc.risk_band thresholds', () => {
  assert.equal(riskBand(1), 'low');
  assert.equal(riskBand(4), 'low');
  assert.equal(riskBand(5), 'medium');
  assert.equal(riskBand(9), 'medium');
  assert.equal(riskBand(10), 'high');
  assert.equal(riskBand(14), 'high');
  assert.equal(riskBand(15), 'critical');
  assert.equal(riskBand(25), 'critical');
});

test('buildHeatmap always returns a full 5x5 grid, even with no risks', () => {
  const heatmap = buildHeatmap([], {});
  assert.equal(heatmap.cells.length, 25);
  assert.equal(heatmap.total, 0);
  assert.equal(heatmap.plotted, 0);
  for (const cell of heatmap.cells) {
    assert.equal(cell.count, 0);
    assert.deepEqual(cell.risks, []);
  }
});

test('buildHeatmap plots a risk into the cell matching its residual likelihood/impact by default', () => {
  const heatmap = buildHeatmap([risk()], {});
  assert.equal(heatmap.basis, 'residual');
  const cell = heatmap.cells.find((c) => c.likelihood === 2 && c.impact === 2);
  assert.equal(cell.count, 1);
  assert.equal(cell.risks[0].id, 'r1');
  assert.equal(cell.risks[0].score, 4);
  assert.equal(cell.band, 'low');
});

test('buildHeatmap plots by inherent likelihood/impact when basis=inherent', () => {
  const heatmap = buildHeatmap([risk()], { basis: 'inherent' });
  const cell = heatmap.cells.find((c) => c.likelihood === 3 && c.impact === 3);
  assert.equal(cell.count, 1);
  assert.equal(cell.risks[0].score, 9);
  assert.equal(cell.band, 'medium');
});

test('buildHeatmap defaults to open risks only', () => {
  const heatmap = buildHeatmap([risk({ status: 'open' }), risk({ id: 'r2', status: 'closed' })], {});
  assert.equal(heatmap.total, 1);
  assert.equal(heatmap.plotted, 1);
});

test('buildHeatmap with status=all includes open and closed risks', () => {
  const heatmap = buildHeatmap([risk({ status: 'open' }), risk({ id: 'r2', status: 'closed' })], { status: 'all' });
  assert.equal(heatmap.total, 2);
  const cell = heatmap.cells.find((c) => c.likelihood === 2 && c.impact === 2);
  assert.equal(cell.count, 2);
});

test('buildHeatmap with status=closed includes only closed risks', () => {
  const heatmap = buildHeatmap([risk({ status: 'open' }), risk({ id: 'r2', status: 'closed' })], { status: 'closed' });
  assert.equal(heatmap.total, 1);
  assert.equal(heatmap.cells.find((c) => c.likelihood === 2 && c.impact === 2).risks[0].id, 'r2');
});

test('buildHeatmap counts multiple risks landing in the same cell', () => {
  const heatmap = buildHeatmap([risk({ id: 'r1' }), risk({ id: 'r2' })], {});
  const cell = heatmap.cells.find((c) => c.likelihood === 2 && c.impact === 2);
  assert.equal(cell.count, 2);
  assert.deepEqual(cell.risks.map((r) => r.id).sort(), ['r1', 'r2']);
});

test('buildHeatmap aggregates band_counts across the whole grid', () => {
  const heatmap = buildHeatmap([
    risk({ id: 'r1', residual_likelihood: 1, residual_impact: 1, residual_score: 1 }), // low
    risk({ id: 'r2', residual_likelihood: 5, residual_impact: 5, residual_score: 25 }), // critical
    risk({ id: 'r3', residual_likelihood: 4, residual_impact: 3, residual_score: 12 }) // high
  ], {});
  assert.deepEqual(heatmap.band_counts, { low: 1, medium: 0, high: 1, critical: 1 });
});

test('buildHeatmap sets unplotted for a risk with an out-of-range or missing score field', () => {
  const heatmap = buildHeatmap([risk({ residual_likelihood: null, residual_impact: null })], {});
  assert.equal(heatmap.unplotted.length, 1);
  assert.equal(heatmap.unplotted[0].id, 'r1');
  assert.equal(heatmap.plotted, 0);
  assert.equal(heatmap.total, 1);
});

test('buildHeatmap rejects an unknown basis via the shared validator', () => {
  assert.throws(() => buildHeatmap([], { basis: 'bogus' }), RiskHeatmapError);
});
