const test = require('node:test');
const assert = require('node:assert/strict');
const { KINDS, STATUSES, validateRequest, validateStatus, isOverdue } = require('./privacy-requests-calc');

test('KINDS and STATUSES match the live CHECK constraints on grc.privacy_requests', () => {
  assert.deepEqual(KINDS, ['access', 'delete', 'correct']);
  assert.deepEqual(STATUSES, ['open', 'in_progress', 'completed', 'rejected']);
});

test('validateRequest accepts a minimal valid submission', () => {
  assert.deepEqual(validateRequest({ subjectName: 'Jane Doe' }), []);
});

test('validateRequest requires a subject name', () => {
  const errors = validateRequest({ subjectName: '  ' });
  assert.ok(errors.some((e) => /subject_name is required/.test(e)));
});

test('validateRequest rejects an unknown kind', () => {
  const errors = validateRequest({ subjectName: 'Jane Doe', kind: 'export' });
  assert.ok(errors.some((e) => /kind must be one of/.test(e)));
});

test('validateRequest rejects an over-length email or phone', () => {
  const errors = validateRequest({ subjectName: 'Jane Doe', subjectEmail: `${'a'.repeat(195)}@x.com`, subjectPhone: '1'.repeat(51) });
  assert.ok(errors.some((e) => /subject_email must be at most/.test(e)));
  assert.ok(errors.some((e) => /subject_phone must be at most/.test(e)));
});

test('validateRequest rejects a malformed date', () => {
  const errors = validateRequest({ subjectName: 'Jane Doe', receivedOn: '12/01/2026' });
  assert.ok(errors.some((e) => /received_on must be a valid date/.test(e)));
});

test('validateRequest rejects a due_on before received_on', () => {
  const errors = validateRequest({ subjectName: 'Jane Doe', receivedOn: '2026-12-10', dueOn: '2026-12-01' });
  assert.ok(errors.some((e) => /due_on cannot be before received_on/.test(e)));
});

test('validateStatus accepts every live status and rejects an unknown one', () => {
  STATUSES.forEach((status) => assert.deepEqual(validateStatus({ status }), []));
  assert.ok(validateStatus({ status: 'archived' }).length > 0);
});

test('isOverdue is true only once due_on has passed and the request is not closed out', () => {
  assert.equal(isOverdue({ due_on: '2026-12-01', status: 'open' }, '2026-12-17'), true);
  assert.equal(isOverdue({ due_on: '2026-12-01', status: 'completed' }, '2026-12-17'), false);
  assert.equal(isOverdue({ due_on: '2027-01-01', status: 'open' }, '2026-12-17'), false);
  assert.equal(isOverdue(null, '2026-12-17'), false);
});
