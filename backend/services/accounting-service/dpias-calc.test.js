const test = require('node:test');
const assert = require('node:assert/strict');
const { validateDpiaInput, validateSignOff, MAX_TEXT, MAX_RISKS } = require('./dpias-calc');

const ACTIVITY_ID = '11111111-1111-1111-1111-111111111111';
const USER_ID = '22222222-2222-2222-2222-222222222222';

test('validateDpiaInput requires a real-looking activity_id', () => {
  const errors = validateDpiaInput({ activityId: 'nope' });
  assert.ok(errors.some((e) => /activity_id/.test(e)));
});

test('validateDpiaInput accepts a minimal valid submission', () => {
  assert.deepEqual(validateDpiaInput({ activityId: ACTIVITY_ID }), []);
});

test('validateDpiaInput rejects a text field over the limit', () => {
  const errors = validateDpiaInput({ activityId: ACTIVITY_ID, necessity: 'x'.repeat(MAX_TEXT + 1) });
  assert.ok(errors.some((e) => /necessity must be at most/.test(e)));
});

test('validateDpiaInput rejects more risks than the live limit', () => {
  const risks = Array.from({ length: MAX_RISKS + 1 }, () => ({ risk: 'r', likelihood: 'remote', severity: 'minimal', residual: 'low' }));
  const errors = validateDpiaInput({ activityId: ACTIVITY_ID, risks });
  assert.ok(errors.some((e) => /risks can have at most/.test(e)));
});

test('validateDpiaInput rejects a risk missing its text or with an unknown enum value', () => {
  const errors = validateDpiaInput({ activityId: ACTIVITY_ID, risks: [{ risk: '', likelihood: 'extreme', severity: 'minimal', residual: 'low' }] });
  assert.ok(errors.some((e) => /risks\[0\]\.risk is required/.test(e)));
  assert.ok(errors.some((e) => /risks\[0\]\.likelihood must be one of/.test(e)));
});

test('validateDpiaInput accepts a well-formed risk list', () => {
  const risks = [{ risk: 'Re-identification from the merged dataset', likelihood: 'possible', severity: 'significant', mitigation: 'Pseudonymise before merge', residual: 'low' }];
  assert.deepEqual(validateDpiaInput({ activityId: ACTIVITY_ID, risks }), []);
});

test('validateSignOff requires a valid outcome and who signed off', () => {
  const errors = validateSignOff({ outcome: 'maybe', signoffBy: 'nope' });
  assert.ok(errors.some((e) => /outcome must be one of/.test(e)));
  assert.ok(errors.some((e) => /signoff_by/.test(e)));
});

test('validateSignOff accepts a well-formed sign-off', () => {
  assert.deepEqual(validateSignOff({ outcome: 'proceed', signoffBy: USER_ID }), []);
});

test('validateSignOff rejects an outcome_note over the limit', () => {
  const errors = validateSignOff({ outcome: 'proceed', signoffBy: USER_ID, outcomeNote: 'x'.repeat(4001) });
  assert.ok(errors.some((e) => /outcome_note must be at most/.test(e)));
});
