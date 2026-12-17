const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./succession-calc');

test('validateCriticality accepts the three allowed values', () => {
  ['high', 'medium', 'low'].forEach((value) => assert.equal(calc.validateCriticality(value), value));
});

test('validateCriticality rejects anything else', () => {
  assert.throws(() => calc.validateCriticality('urgent'), { status: 400 });
});

test('validateReadiness rejects an unknown bucket', () => {
  assert.throws(() => calc.validateReadiness('soon'), { status: 400 });
});

test('validateRating1to3 accepts 1, 2 and 3 and rejects 0 and 4', () => {
  [1, 2, 3].forEach((value) => assert.equal(calc.validateRating1to3(value, 'bad'), value));
  assert.throws(() => calc.validateRating1to3(0, 'bad'), { status: 400 });
  assert.throws(() => calc.validateRating1to3(4, 'bad'), { status: 400 });
});

test('validateRating1to3 accepts a numeric string from a query param', () => {
  assert.equal(calc.validateRating1to3('2', 'bad'), 2);
});

test('benchStrengthReport marks a role covered when a successor is ready now', () => {
  const report = calc.benchStrengthReport({
    keyRoles: [{ id: 'r1', title: 'Head of Ops', criticality: 'high', incumbent_id: 'e1', incumbent_flight_risk: 'low', is_active: true }],
    successors: [{ role_id: 'r1', readiness: '1_2_years' }, { role_id: 'r1', readiness: 'now' }]
  });
  assert.equal(report.roles[0].status, 'covered');
  assert.equal(report.roles[0].best_readiness, 'now');
  assert.equal(report.roles[0].successor_count, 2);
  assert.equal(report.summary.covered, 1);
});

test('benchStrengthReport marks a role building when the best successor is not ready now', () => {
  const report = calc.benchStrengthReport({
    keyRoles: [{ id: 'r1', title: 'Head of Ops', criticality: 'medium', incumbent_id: 'e1', incumbent_flight_risk: 'low', is_active: true }],
    successors: [{ role_id: 'r1', readiness: '3_plus_years' }]
  });
  assert.equal(report.roles[0].status, 'building');
  assert.equal(report.summary.building, 1);
});

test('benchStrengthReport marks a role with no successors as exposed', () => {
  const report = calc.benchStrengthReport({
    keyRoles: [{ id: 'r1', title: 'Head of Ops', criticality: 'high', incumbent_id: 'e1', incumbent_flight_risk: 'low', is_active: true }],
    successors: []
  });
  assert.equal(report.roles[0].status, 'exposed');
  assert.equal(report.roles[0].successor_count, 0);
  assert.equal(report.summary.exposed, 1);
});

test('benchStrengthReport flags urgent only for high/medium criticality, flight-risk incumbent, not covered', () => {
  const report = calc.benchStrengthReport({
    keyRoles: [
      { id: 'r1', title: 'CFO', criticality: 'high', incumbent_id: 'e1', incumbent_flight_risk: 'high', is_active: true },
      { id: 'r2', title: 'Office Manager', criticality: 'low', incumbent_id: 'e2', incumbent_flight_risk: 'high', is_active: true },
      { id: 'r3', title: 'CTO', criticality: 'high', incumbent_id: 'e3', incumbent_flight_risk: 'high', is_active: true }
    ],
    successors: [{ role_id: 'r3', readiness: 'now' }]
  });
  const byId = Object.fromEntries(report.roles.map((role) => [role.role_id, role]));
  assert.equal(byId.r1.urgent, true, 'high criticality + flight risk + exposed is urgent');
  assert.equal(byId.r2.urgent, false, 'low criticality is never urgent, even exposed and flight-risk');
  assert.equal(byId.r3.urgent, false, 'covered roles are never urgent');
  assert.equal(report.summary.urgent, 1);
});

test('benchStrengthReport excludes inactive key roles', () => {
  const report = calc.benchStrengthReport({
    keyRoles: [{ id: 'r1', title: 'Retired Role', criticality: 'high', incumbent_id: null, incumbent_flight_risk: null, is_active: false }],
    successors: []
  });
  assert.equal(report.roles.length, 0);
  assert.equal(report.summary.total_roles, 0);
});

test('benchStrengthReport sorts urgent roles first', () => {
  const report = calc.benchStrengthReport({
    keyRoles: [
      { id: 'r1', title: 'Safe', criticality: 'high', incumbent_id: 'e1', incumbent_flight_risk: 'low', is_active: true },
      { id: 'r2', title: 'Urgent', criticality: 'high', incumbent_id: 'e2', incumbent_flight_risk: 'high', is_active: true }
    ],
    successors: []
  });
  assert.equal(report.roles[0].role_id, 'r2');
});
