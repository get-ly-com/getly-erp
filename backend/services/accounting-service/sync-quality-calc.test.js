const test = require('node:test');
const assert = require('node:assert/strict');
const { validateRule, rankRuleTypeCounts } = require('./sync-quality-calc');

test('validateRule requires a field', () => {
  const errors = validateRule({ rule_type: 'required' });
  assert.ok(errors.some((e) => /field is required/.test(e)));
});

test('validateRule rejects an unknown rule_type', () => {
  const errors = validateRule({ field: 'email', rule_type: 'nonsense' });
  assert.ok(errors.some((e) => /rule_type must be one of/.test(e)));
});

test('validateRule accepts a bare required rule with no rule_value', () => {
  const errors = validateRule({ field: 'email', rule_type: 'required' });
  assert.deepEqual(errors, []);
});

test('validateRule rejects a format rule with no rule_value', () => {
  const errors = validateRule({ field: 'email', rule_type: 'format', rule_value: '' });
  assert.ok(errors.some((e) => /rule_value \(a regular expression\) is required/.test(e)));
});

test('validateRule accepts a format rule with a rule_value', () => {
  const errors = validateRule({ field: 'email', rule_type: 'format', rule_value: '^.+@.+$' });
  assert.deepEqual(errors, []);
});

test('validateRule rejects a non-positive max_length', () => {
  assert.ok(validateRule({ field: 'name', rule_type: 'max_length', rule_value: '0' }).length > 0);
  assert.ok(validateRule({ field: 'name', rule_type: 'max_length', rule_value: 'abc' }).length > 0);
  assert.ok(validateRule({ field: 'name', rule_type: 'max_length', rule_value: '-5' }).length > 0);
});

test('validateRule accepts a positive integer max_length', () => {
  const errors = validateRule({ field: 'name', rule_type: 'max_length', rule_value: '255' });
  assert.deepEqual(errors, []);
});

test('rankRuleTypeCounts sorts worst-first', () => {
  const ranked = rankRuleTypeCounts({ required: 2, format: 9, max_length: 5 });
  assert.deepEqual(ranked.map((r) => r.rule_type), ['format', 'max_length', 'required']);
});

test('rankRuleTypeCounts handles an empty summary', () => {
  assert.deepEqual(rankRuleTypeCounts({}), []);
  assert.deepEqual(rankRuleTypeCounts(), []);
});
