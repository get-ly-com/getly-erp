// Pure arithmetic tests for the risk scenario cost-effectiveness comparison -- no database, no
// network. RED (written before risk-scenario-calc.js exists) then GREEN once it's implemented.
const test = require('node:test');
const assert = require('node:assert/strict');
const { scenarioScore, riskScore, compareScenarios, RiskScenarioError } = require('./risk-scenario-calc');

test('riskScore multiplies likelihood by impact', () => {
  // Arrange
  const risk = { residual_likelihood: 4, residual_impact: 3 };
  // Act
  const score = riskScore(risk);
  // Assert
  assert.equal(score, 12);
});

test('scenarioScore multiplies a scenario\'s own likelihood by impact', () => {
  // Arrange
  const scenario = { likelihood: 2, impact: 3 };
  // Act / Assert
  assert.equal(scenarioScore(scenario), 6);
});

test('compareScenarios computes risk_reduction as baseline score minus scenario score', () => {
  // Arrange: baseline residual score 4*4=16
  const risk = { residual_likelihood: 4, residual_impact: 4 };
  const scenarios = [
    { id: 's1', name: 'Add control A', estimated_cost: 1000, likelihood: 2, impact: 2 }, // score 4
  ];
  // Act
  const result = compareScenarios({ risk, scenarios });
  // Assert
  assert.equal(result.baseline.score, 16);
  assert.equal(result.scenarios[0].score, 4);
  assert.equal(result.scenarios[0].risk_reduction, 12);
});

test('compareScenarios computes cost_per_point as cost divided by risk_reduction', () => {
  // Arrange
  const risk = { residual_likelihood: 4, residual_impact: 4 }; // 16
  const scenarios = [
    { id: 's1', name: 'Cheap but effective', estimated_cost: 1200, likelihood: 2, impact: 2 }, // score 4, reduction 12
  ];
  // Act
  const result = compareScenarios({ risk, scenarios });
  // Assert
  assert.equal(result.scenarios[0].cost_per_point, 100);
});

test('compareScenarios ranks scenarios best-value (lowest cost per point) first', () => {
  // Arrange: baseline 5*5=25
  const risk = { residual_likelihood: 5, residual_impact: 5 };
  const scenarios = [
    { id: 'expensive', name: 'Gold-plated fix', estimated_cost: 5000, likelihood: 1, impact: 1 }, // score 1, reduction 24, cpp 208.33
    { id: 'cheap', name: 'Cheap partial fix', estimated_cost: 600, likelihood: 3, impact: 3 }, // score 9, reduction 16, cpp 37.5
    { id: 'mid', name: 'Mid-tier fix', estimated_cost: 1000, likelihood: 2, impact: 2 }, // score 4, reduction 21, cpp 47.6
  ];
  // Act
  const result = compareScenarios({ risk, scenarios });
  // Assert: cheap (37.5) beats mid (47.6) beats expensive (208.33)
  assert.deepEqual(result.scenarios.map((s) => s.id), ['cheap', 'mid', 'expensive']);
  assert.deepEqual(result.scenarios.map((s) => s.rank), [1, 2, 3]);
});

test('compareScenarios ranks a free scenario with any positive reduction as rank 1 (cost_per_point 0)', () => {
  // Arrange
  const risk = { residual_likelihood: 4, residual_impact: 4 }; // 16
  const scenarios = [
    { id: 'paid', name: 'Paid fix', estimated_cost: 500, likelihood: 2, impact: 2 }, // score 4, reduction 12, cpp 41.67
    { id: 'free', name: 'Free process change', estimated_cost: 0, likelihood: 3, impact: 2 }, // score 6, reduction 10, cpp 0
  ];
  // Act
  const result = compareScenarios({ risk, scenarios });
  // Assert
  assert.equal(result.scenarios[0].id, 'free');
  assert.equal(result.scenarios[0].cost_per_point, 0);
  assert.equal(result.scenarios[0].rank, 1);
});

test('compareScenarios pushes a scenario with no improvement (reduction <= 0) to the end with a null rank and null cost_per_point', () => {
  // Arrange
  const risk = { residual_likelihood: 3, residual_impact: 3 }; // 9
  const scenarios = [
    { id: 'helps', name: 'Helps', estimated_cost: 300, likelihood: 2, impact: 2 }, // score 4, reduction 5
    { id: 'worsens', name: 'Backfires', estimated_cost: 300, likelihood: 4, impact: 4 }, // score 16, reduction -7
    { id: 'no_change', name: 'No change', estimated_cost: 100, likelihood: 3, impact: 3 }, // score 9, reduction 0
  ];
  // Act
  const result = compareScenarios({ risk, scenarios });
  // Assert
  assert.equal(result.scenarios[0].id, 'helps');
  assert.equal(result.scenarios[0].rank, 1);
  const tail = result.scenarios.slice(1).map((s) => s.id).sort();
  assert.deepEqual(tail, ['no_change', 'worsens']);
  for (const s of result.scenarios.slice(1)) {
    assert.equal(s.rank, null);
    assert.equal(s.cost_per_point, null);
  }
});

test('compareScenarios returns an empty scenarios list when there are no scenarios', () => {
  // Arrange
  const risk = { residual_likelihood: 2, residual_impact: 2 };
  // Act
  const result = compareScenarios({ risk, scenarios: [] });
  // Assert
  assert.equal(result.baseline.score, 4);
  assert.deepEqual(result.scenarios, []);
});

test('compareScenarios throws a RiskScenarioError when the risk is missing', () => {
  assert.throws(() => compareScenarios({ risk: null, scenarios: [] }), RiskScenarioError);
});

test('compareScenarios throws a RiskScenarioError when a scenario has an invalid likelihood', () => {
  const risk = { residual_likelihood: 3, residual_impact: 3 };
  assert.throws(
    () => compareScenarios({ risk, scenarios: [{ id: 'bad', likelihood: 0, impact: 2, estimated_cost: 10 }] }),
    RiskScenarioError,
  );
});

test('compareScenarios throws a RiskScenarioError on a negative estimated_cost', () => {
  const risk = { residual_likelihood: 3, residual_impact: 3 };
  assert.throws(
    () => compareScenarios({ risk, scenarios: [{ id: 'bad', likelihood: 2, impact: 2, estimated_cost: -5 }] }),
    RiskScenarioError,
  );
});

test('parseScenarioInput trims name, defaults mitigation_description/status, and validates bounds', () => {
  const { parseScenarioInput } = require('./risk-scenario-calc');
  const parsed = parseScenarioInput({ name: '  Add MFA  ', estimated_cost: '250', likelihood: 2, impact: 3 });
  assert.equal(parsed.name, 'Add MFA');
  assert.equal(parsed.mitigation_description, '');
  assert.equal(parsed.status, 'proposed');
  assert.equal(parsed.estimated_cost, 250);
  assert.equal(parsed.likelihood, 2);
  assert.equal(parsed.impact, 3);
});

test('parseScenarioInput rejects a blank name', () => {
  const { parseScenarioInput } = require('./risk-scenario-calc');
  assert.throws(() => parseScenarioInput({ name: '   ', estimated_cost: 1, likelihood: 1, impact: 1 }), RiskScenarioError);
});

test('parseScenarioInput rejects an out-of-range status', () => {
  const { parseScenarioInput } = require('./risk-scenario-calc');
  assert.throws(
    () => parseScenarioInput({ name: 'x', estimated_cost: 1, likelihood: 1, impact: 1, status: 'maybe' }),
    RiskScenarioError,
  );
});
