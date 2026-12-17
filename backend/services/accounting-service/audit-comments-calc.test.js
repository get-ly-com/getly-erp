// Tests for the audit-comment validation rules (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const { SUBJECT_TYPES, validateComment } = require('./audit-comments-calc');

test('SUBJECT_TYPES lists exactly the audit engagement and step subjects', () => {
  assert.deepEqual(SUBJECT_TYPES, ['audit_engagement', 'audit_engagement_step']);
});

test('a well-formed comment has no errors', () => {
  const errors = validateComment({ subjectType: 'audit_engagement_step', body: 'Looks fine, evidence attached.' });
  assert.deepEqual(errors, []);
});

test('rejects an unknown subject_type', () => {
  const errors = validateComment({ subjectType: 'invoice', body: 'hi' });
  assert.ok(errors.some((message) => /subject_type/i.test(message)));
});

test('rejects a missing subject_type', () => {
  const errors = validateComment({ body: 'hi' });
  assert.ok(errors.some((message) => /subject_type/i.test(message)));
});

test('rejects a missing or blank body', () => {
  const missing = validateComment({ subjectType: 'audit_engagement' });
  const blank = validateComment({ subjectType: 'audit_engagement', body: '   ' });
  assert.ok(missing.some((message) => /body is required/.test(message)));
  assert.ok(blank.some((message) => /body is required/.test(message)));
});

test('rejects an overlong body', () => {
  const errors = validateComment({ subjectType: 'audit_engagement', body: 'x'.repeat(4001) });
  assert.ok(errors.some((message) => /body must be at most/.test(message)));
});

test('collects every error at once rather than stopping at the first', () => {
  const errors = validateComment({ subjectType: 'nope', body: '' });
  assert.equal(errors.length, 2);
});
