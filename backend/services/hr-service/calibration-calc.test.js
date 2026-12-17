const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./calibration-calc');

test('validateName accepts a trimmed name and rejects blank or too-long', () => {
  assert.equal(calc.validateName('  Engineering Q4  '), 'Engineering Q4');
  assert.throws(() => calc.validateName(''), { status: 400 });
  assert.throws(() => calc.validateName('   '), { status: 400 });
  assert.throws(() => calc.validateName('x'.repeat(201)), { status: 400 });
});

test('validateReason requires a non-blank reason up to 500 characters', () => {
  assert.equal(calc.validateReason('  Normalized against peer group  '), 'Normalized against peer group');
  assert.throws(() => calc.validateReason(''), { status: 400 });
  assert.throws(() => calc.validateReason(undefined), { status: 400 });
  assert.throws(() => calc.validateReason('x'.repeat(501)), { status: 400 });
});

test('validateRating accepts whole numbers 1 to 5 and rejects everything else', () => {
  [1, 2, 3, 4, 5].forEach((value) => assert.equal(calc.validateRating(value), value));
  assert.throws(() => calc.validateRating(0), { status: 400 });
  assert.throws(() => calc.validateRating(6), { status: 400 });
  assert.throws(() => calc.validateRating(2.5), { status: 400 });
  assert.throws(() => calc.validateRating('not a number'), { status: 400 });
});

test('validateRating accepts a numeric string from the request body', () => {
  assert.equal(calc.validateRating('4'), 4);
});

test('validatePotential is optional, but 1 to 3 when given', () => {
  assert.equal(calc.validatePotential(undefined), null);
  assert.equal(calc.validatePotential(null), null);
  assert.equal(calc.validatePotential(''), null);
  [1, 2, 3].forEach((value) => assert.equal(calc.validatePotential(value), value));
  assert.throws(() => calc.validatePotential(0), { status: 400 });
  assert.throws(() => calc.validatePotential(4), { status: 400 });
});

const EMPLOYEE_1 = '11111111-1111-1111-1111-111111111111';
const EMPLOYEE_2 = '22222222-2222-2222-2222-222222222222';

test('uniqueIds requires a non-empty array of valid UUIDs', () => {
  assert.deepEqual(calc.uniqueIds([EMPLOYEE_1, EMPLOYEE_2], 'employee'), [EMPLOYEE_1, EMPLOYEE_2]);
  assert.throws(() => calc.uniqueIds([], 'employee'), { status: 400 });
  assert.throws(() => calc.uniqueIds(undefined, 'employee'), { status: 400 });
  assert.throws(() => calc.uniqueIds(['not-a-uuid'], 'employee'), { status: 400 });
});

test('uniqueIds dedupes repeated ids', () => {
  assert.deepEqual(calc.uniqueIds([EMPLOYEE_1, EMPLOYEE_1], 'employee'), [EMPLOYEE_1]);
});

test('uniqueIds rejects more ids than the cap', () => {
  const many = Array.from({ length: 3 }, (_, i) => `1111111${i}-1111-1111-1111-111111111111`);
  assert.throws(() => calc.uniqueIds(many, 'employee', 2), { status: 400 });
});

test('buildSessionView falls back to the manager rating when nobody has calibrated the employee yet', () => {
  const view = calc.buildSessionView({
    session: { id: 's1', cycle_id: 'c1', status: 'open' },
    members: [{ user_id: 'u1' }],
    employeeRows: [{ id: EMPLOYEE_1, first_name: 'Ada', last_name: 'Lovelace' }],
    appraisalRows: [{ employee_id: EMPLOYEE_1, manager_rating: 3 }],
    ratingRows: [],
    adjustmentRows: []
  });
  assert.equal(view.employees.length, 1);
  assert.equal(view.employees[0].manager_rating, 3);
  assert.equal(view.employees[0].calibrated_rating, 3, 'falls back to the manager rating with no calibration yet');
  assert.equal(view.employees[0].calibrated_potential, null);
  assert.deepEqual(view.employees[0].adjustments, []);
});

test('buildSessionView prefers the calibrated rating over the manager rating once one exists', () => {
  const view = calc.buildSessionView({
    session: { id: 's1', cycle_id: 'c1', status: 'open' },
    members: [],
    employeeRows: [{ id: EMPLOYEE_1, first_name: 'Ada', last_name: 'Lovelace' }],
    appraisalRows: [{ employee_id: EMPLOYEE_1, manager_rating: 3 }],
    ratingRows: [{ employee_id: EMPLOYEE_1, rating: 4, potential: 2, note: 'Raised after discussion' }],
    adjustmentRows: []
  });
  assert.equal(view.employees[0].calibrated_rating, 4);
  assert.equal(view.employees[0].calibrated_potential, 2);
  assert.equal(view.employees[0].note, 'Raised after discussion');
});

test('buildSessionView groups each employee\'s adjustments, newest first', () => {
  const view = calc.buildSessionView({
    session: { id: 's1', cycle_id: 'c1', status: 'open' },
    members: [],
    employeeRows: [
      { id: EMPLOYEE_1, first_name: 'Ada', last_name: 'Lovelace' },
      { id: EMPLOYEE_2, first_name: 'Grace', last_name: 'Hopper' }
    ],
    appraisalRows: [],
    ratingRows: [],
    adjustmentRows: [
      { employee_id: EMPLOYEE_1, new_rating: 3, reason: 'first', created_at: '2026-12-01T00:00:00Z' },
      { employee_id: EMPLOYEE_1, new_rating: 4, reason: 'second', created_at: '2026-12-02T00:00:00Z' },
      { employee_id: EMPLOYEE_2, new_rating: 5, reason: 'other employee', created_at: '2026-12-01T00:00:00Z' }
    ]
  });
  const ada = view.employees.find((row) => row.employee.id === EMPLOYEE_1);
  const grace = view.employees.find((row) => row.employee.id === EMPLOYEE_2);
  assert.equal(ada.adjustments.length, 2);
  assert.equal(ada.adjustments[0].reason, 'second', 'newest adjustment first');
  assert.equal(grace.adjustments.length, 1);
  assert.equal(grace.adjustments[0].reason, 'other employee');
});
