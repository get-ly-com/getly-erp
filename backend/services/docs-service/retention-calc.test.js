// Run: node --test retention-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./retention-calc');

const throws400 = (fn, pattern) => assert.throws(fn, (error) => error.status === 400 && pattern.test(error.message));

test('validateRetentionRule rejects a missing name', () => {
  throws400(() => calc.validateRetentionRule({ match_tag: 'invoice', keep_years: 7 }), /name/i);
});

test('validateRetentionRule rejects a rule with neither tag nor workspace', () => {
  throws400(() => calc.validateRetentionRule({ name: 'Invoices', keep_years: 7 }), /tag or a workspace/i);
});

test('validateRetentionRule rejects a keep_years outside 1-100', () => {
  throws400(() => calc.validateRetentionRule({ name: 'Invoices', match_tag: 'invoice', keep_years: 0 }), /years/i);
  throws400(() => calc.validateRetentionRule({ name: 'Invoices', match_tag: 'invoice', keep_years: 101 }), /years/i);
  throws400(() => calc.validateRetentionRule({ name: 'Invoices', match_tag: 'invoice', keep_years: 7.5 }), /years/i);
});

test('validateRetentionRule accepts a workspace-only rule and defaults active to true', () => {
  // Arrange
  const input = { name: 'Contracts', workspace_id: 'ws-1', keep_years: 10 };
  // Act
  const rule = calc.validateRetentionRule(input);
  // Assert
  assert.deepEqual(rule, { name: 'Contracts', match_tag: null, workspace_id: 'ws-1', keep_years: 10, active: true });
});

test('validateRetentionRule trims and caps the name and tag', () => {
  // Arrange
  const input = { name: '  Invoices  ', match_tag: '  invoice  ', keep_years: 7 };
  // Act
  const rule = calc.validateRetentionRule(input);
  // Assert
  assert.equal(rule.name, 'Invoices');
  assert.equal(rule.match_tag, 'invoice');
});

test('validateHoldReason rejects an empty or whitespace-only reason', () => {
  throws400(() => calc.validateHoldReason(''), /why/i);
  throws400(() => calc.validateHoldReason('   '), /why/i);
  throws400(() => calc.validateHoldReason(undefined), /why/i);
});

test('validateHoldReason trims and caps at 300 characters', () => {
  // Arrange
  const long = `  ${'a'.repeat(400)}  `;
  // Act
  const reason = calc.validateHoldReason(long);
  // Assert
  assert.equal(reason.length, 300);
});

test('summarizeDue returns zero counts for an empty list', () => {
  // Arrange / Act
  const summary = calc.summarizeDue([]);
  // Assert
  assert.deepEqual(summary, { total: 0, eligible_count: 0, held_count: 0, eligible: [], held: [] });
});

test('summarizeDue splits held documents from eligible ones, never dropping either', () => {
  // Arrange
  const dueList = [
    { id: 'a', held: false },
    { id: 'b', held: true, legal_hold_reason: 'Under audit' },
    { id: 'c', held: false }
  ];
  // Act
  const summary = calc.summarizeDue(dueList);
  // Assert
  assert.equal(summary.total, 3);
  assert.equal(summary.eligible_count, 2);
  assert.equal(summary.held_count, 1);
  assert.deepEqual(summary.eligible.map((d) => d.id), ['a', 'c']);
  assert.deepEqual(summary.held.map((d) => d.id), ['b']);
});

test('summarizeDue tolerates a non-array input instead of throwing', () => {
  // Arrange / Act
  const summary = calc.summarizeDue(null);
  // Assert
  assert.equal(summary.total, 0);
});
