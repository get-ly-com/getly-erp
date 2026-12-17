// Tests for the leave accrual rule CRUD and run/undo request helpers. No database, no network.
const test = require('node:test');
const assert = require('node:assert/strict');
const { accrualRuleFields, parseMonth } = require('./leave-accrual-calc');

const LEAVE_TYPE = '11111111-1111-1111-1111-111111111111';
const RULE_ID = '22222222-2222-2222-2222-222222222222';

// ---------- accrualRuleFields: required fields ----------

test('accrualRuleFields requires a name', () => {
  assert.throws(
    () => accrualRuleFields({ leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1.5 }),
    /Enter a name/
  );
});

test('accrualRuleFields requires a valid leave type id', () => {
  assert.throws(
    () => accrualRuleFields({ name: 'Standard monthly', leave_type_id: 'nope', method: 'per_month', days_per_month: 1.5 }),
    /Choose a leave type/
  );
});

test('accrualRuleFields requires a known method', () => {
  assert.throws(
    () => accrualRuleFields({ name: 'Standard monthly', leave_type_id: LEAVE_TYPE, method: 'weekly' }),
    /Choose how leave accrues/
  );
});

// ---------- accrualRuleFields: per_month method ----------

test('accrualRuleFields requires days_per_month for the per_month method', () => {
  assert.throws(
    () => accrualRuleFields({ name: 'Standard monthly', leave_type_id: LEAVE_TYPE, method: 'per_month' }),
    /days accrued a month/
  );
});

test('accrualRuleFields builds a clean payload for a per_month rule', () => {
  const fields = accrualRuleFields({
    name: '  Standard monthly  ',
    leave_type_id: LEAVE_TYPE,
    method: 'per_month',
    days_per_month: '1.5',
    max_balance: '5',
    applies_to: 'full_time'
  });
  assert.equal(fields.name, 'Standard monthly');
  assert.equal(fields.leave_type_id, LEAVE_TYPE);
  assert.equal(fields.method, 'per_month');
  assert.equal(fields.days_per_month, 1.5);
  assert.equal(fields.max_balance, 5);
  assert.equal(fields.applies_to, 'full_time');
  assert.equal(fields.pro_rata_part_time, true);
  assert.equal(fields.full_time_hours, 40);
  assert.equal(fields.waiting_days, 0);
  assert.equal(fields.is_active, true);
  assert.equal(fields.id, undefined);
});

// ---------- accrualRuleFields: per_hour_worked method ----------

test('accrualRuleFields requires earn_hours and per_hours_worked for per_hour_worked', () => {
  assert.throws(
    () => accrualRuleFields({ name: 'Hourly', leave_type_id: LEAVE_TYPE, method: 'per_hour_worked', earn_hours: 1 }),
    /hours earned.*hours worked/
  );
});

test('accrualRuleFields builds a clean payload for a per_hour_worked rule', () => {
  const fields = accrualRuleFields({
    name: 'Hourly',
    leave_type_id: LEAVE_TYPE,
    method: 'per_hour_worked',
    earn_hours: '1',
    per_hours_worked: '40'
  });
  assert.equal(fields.method, 'per_hour_worked');
  assert.equal(fields.earn_hours, 1);
  assert.equal(fields.per_hours_worked, 40);
  assert.equal(fields.days_per_month, null);
});

// ---------- accrualRuleFields: carries an id through for updates ----------

test('accrualRuleFields keeps a valid id for updates and drops an invalid one', () => {
  const withId = accrualRuleFields({
    id: RULE_ID, name: 'Standard monthly', leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1.5
  });
  assert.equal(withId.id, RULE_ID);

  const withBadId = accrualRuleFields({
    id: 'not-a-uuid', name: 'Standard monthly', leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1.5
  });
  assert.equal(withBadId.id, undefined);
});

// ---------- accrualRuleFields: tenure bands ----------

test('accrualRuleFields passes through valid tenure bands', () => {
  const fields = accrualRuleFields({
    name: 'Tenure-based', leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1,
    tenure_bands: [{ after_years: 2, days_per_month: 1.5 }, { after_years: 5, days_per_month: 2 }]
  });
  assert.deepEqual(fields.tenure_bands, [{ after_years: 2, days_per_month: 1.5 }, { after_years: 5, days_per_month: 2 }]);
});

test('accrualRuleFields rejects a tenure band outside bounds', () => {
  assert.throws(
    () => accrualRuleFields({
      name: 'Tenure-based', leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1,
      tenure_bands: [{ after_years: 0, days_per_month: 1.5 }]
    }),
    /years of service between 1 and 60/
  );
  assert.throws(
    () => accrualRuleFields({
      name: 'Tenure-based', leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1,
      tenure_bands: [{ after_years: 2, days_per_month: 40 }]
    }),
    /days a month between 0 and 31/
  );
});

test('accrualRuleFields rejects more than 10 tenure bands', () => {
  const bands = Array.from({ length: 11 }, (_, i) => ({ after_years: i + 1, days_per_month: 1 }));
  assert.throws(
    () => accrualRuleFields({ name: 'Too many', leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1, tenure_bands: bands }),
    /up to 10 tenure bands/
  );
});

// ---------- accrualRuleFields: other bounds ----------

test('accrualRuleFields rejects an unknown applies_to', () => {
  assert.throws(
    () => accrualRuleFields({ name: 'Standard', leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1, applies_to: 'everyone' }),
    /who the rule applies to/
  );
});

test('accrualRuleFields rejects a non-integer or out-of-range waiting_days', () => {
  assert.throws(
    () => accrualRuleFields({ name: 'Standard', leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1, waiting_days: 2.5 }),
    /Waiting days must be a whole number/
  );
  assert.throws(
    () => accrualRuleFields({ name: 'Standard', leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1, waiting_days: 1000 }),
    /Waiting days must be a whole number/
  );
});

test('accrualRuleFields defaults is_active to true and respects an explicit false', () => {
  const active = accrualRuleFields({ name: 'Standard', leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1 });
  assert.equal(active.is_active, true);
  const inactive = accrualRuleFields({ name: 'Standard', leave_type_id: LEAVE_TYPE, method: 'per_month', days_per_month: 1, is_active: false });
  assert.equal(inactive.is_active, false);
});

// ---------- parseMonth ----------

test('parseMonth accepts YYYY-MM and normalizes to the first of the month', () => {
  assert.equal(parseMonth('2026-12'), '2026-12-01');
});

test('parseMonth accepts a full date already on the first of the month', () => {
  assert.equal(parseMonth('2026-12-01'), '2026-12-01');
});

test('parseMonth rejects a missing, malformed, or out-of-range month', () => {
  assert.throws(() => parseMonth(undefined), /Choose a month to run/);
  assert.throws(() => parseMonth(''), /Choose a month to run/);
  assert.throws(() => parseMonth('next month'), /Choose a month to run/);
  assert.throws(() => parseMonth('2026-13'), /Choose a month to run/);
  assert.throws(() => parseMonth('2026-00'), /Choose a month to run/);
});
