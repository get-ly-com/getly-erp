// Tests for the evidence-attachment validation rules (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const { SUBJECT_TYPES, validateEvidence, hasPathTraversal } = require('./evidence-calc');

test('SUBJECT_TYPES lists exactly the audit step and SOX control sample subjects', () => {
  assert.deepEqual(SUBJECT_TYPES, ['audit_engagement_step', 'sox_control_sample']);
});

test('a well-formed attachment has no errors', () => {
  const errors = validateEvidence({
    subjectType: 'audit_engagement_step',
    filePath: 'evidence/2026/step-1.pdf',
    fileName: 'step-1.pdf',
    description: 'Signed sign-off from the controller',
  });
  assert.deepEqual(errors, []);
});

test('a well-formed attachment with no description has no errors', () => {
  const errors = validateEvidence({
    subjectType: 'sox_control_sample',
    filePath: 'evidence/pay-run.pdf',
    fileName: 'pay-run.pdf',
  });
  assert.deepEqual(errors, []);
});

test('rejects an unknown subject_type', () => {
  const errors = validateEvidence({ subjectType: 'invoice', filePath: 'a.pdf', fileName: 'a.pdf' });
  assert.ok(errors.some((message) => /subject_type/i.test(message)));
});

test('rejects a missing subject_type', () => {
  const errors = validateEvidence({ filePath: 'a.pdf', fileName: 'a.pdf' });
  assert.ok(errors.some((message) => /subject_type/i.test(message)));
});

test('rejects a missing or blank file_path', () => {
  const missing = validateEvidence({ subjectType: 'sox_control_sample', fileName: 'a.pdf' });
  const blank = validateEvidence({ subjectType: 'sox_control_sample', filePath: '   ', fileName: 'a.pdf' });
  assert.ok(missing.some((message) => /file_path is required/.test(message)));
  assert.ok(blank.some((message) => /file_path is required/.test(message)));
});

test('rejects a missing or blank file_name', () => {
  const missing = validateEvidence({ subjectType: 'sox_control_sample', filePath: 'a.pdf' });
  const blank = validateEvidence({ subjectType: 'sox_control_sample', filePath: 'a.pdf', fileName: '  ' });
  assert.ok(missing.some((message) => /file_name is required/.test(message)));
  assert.ok(blank.some((message) => /file_name is required/.test(message)));
});

test('rejects a file_path that climbs out with ..', () => {
  const errors = validateEvidence({ subjectType: 'sox_control_sample', filePath: '../../etc/passwd', fileName: 'a.pdf' });
  assert.ok(errors.some((message) => /\.\./.test(message)));
});

test('hasPathTraversal flags a .. segment with either slash style, not a legitimate path', () => {
  assert.equal(hasPathTraversal('a/../b'), true);
  assert.equal(hasPathTraversal('a\\..\\b'), true);
  assert.equal(hasPathTraversal('..'), true);
  assert.equal(hasPathTraversal('a/b.pdf'), false);
  assert.equal(hasPathTraversal('folder.name/report..final.pdf'), false);
});

test('rejects an overlong file_path', () => {
  const errors = validateEvidence({ subjectType: 'sox_control_sample', filePath: 'x'.repeat(1001), fileName: 'a.pdf' });
  assert.ok(errors.some((message) => /file_path must be at most/.test(message)));
});

test('rejects an overlong file_name', () => {
  const errors = validateEvidence({ subjectType: 'sox_control_sample', filePath: 'a.pdf', fileName: 'x'.repeat(301) });
  assert.ok(errors.some((message) => /file_name must be at most/.test(message)));
});

test('rejects an overlong description', () => {
  const errors = validateEvidence({
    subjectType: 'sox_control_sample', filePath: 'a.pdf', fileName: 'a.pdf', description: 'x'.repeat(2001),
  });
  assert.ok(errors.some((message) => /description must be at most/.test(message)));
});

test('collects every error at once rather than stopping at the first', () => {
  const errors = validateEvidence({ subjectType: 'nope', filePath: '', fileName: '' });
  assert.equal(errors.length, 3);
});
