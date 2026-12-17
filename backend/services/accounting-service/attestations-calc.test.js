const test = require('node:test');
const assert = require('node:assert/strict');

const { validateAttestation, validateResponse, isOverdue, MAX_TITLE, MAX_STATEMENT } = require('./attestations-calc');

// --- validateAttestation ---

test('validateAttestation accepts a minimal valid request', () => {
  const errors = validateAttestation({ title: 'Q3 SOX attestation', statement: 'I attest our Q3 controls operated effectively.' });
  assert.deepEqual(errors, []);
});

test('validateAttestation requires a title', () => {
  const errors = validateAttestation({ title: '  ', statement: 'something' });
  assert.ok(errors.includes('title is required'));
});

test('validateAttestation requires a statement', () => {
  const errors = validateAttestation({ title: 'Title', statement: '' });
  assert.ok(errors.includes('statement is required'));
});

test('validateAttestation rejects an over-long title', () => {
  const errors = validateAttestation({ title: 'x'.repeat(MAX_TITLE + 1), statement: 'ok' });
  assert.ok(errors.some((e) => e.includes('title must be at most')));
});

test('validateAttestation rejects an over-long statement', () => {
  const errors = validateAttestation({ title: 'ok', statement: 'x'.repeat(MAX_STATEMENT + 1) });
  assert.ok(errors.some((e) => e.includes('statement must be at most')));
});

test('validateAttestation rejects a malformed due_on', () => {
  const errors = validateAttestation({ title: 'ok', statement: 'ok', dueOn: 'next tuesday' });
  assert.ok(errors.some((e) => e.includes('due_on must be a valid date')));
});

test('validateAttestation accepts a well-formed due_on', () => {
  const errors = validateAttestation({ title: 'ok', statement: 'ok', dueOn: '2027-01-15' });
  assert.deepEqual(errors, []);
});

test('validateAttestation accepts an absent due_on', () => {
  const errors = validateAttestation({ title: 'ok', statement: 'ok', dueOn: null });
  assert.deepEqual(errors, []);
});

// --- validateResponse ---

test('validateResponse accepts a confirmed answer with no comment', () => {
  const errors = validateResponse({ answer: 'confirmed' });
  assert.deepEqual(errors, []);
});

test('validateResponse rejects an unknown answer', () => {
  const errors = validateResponse({ answer: 'maybe' });
  assert.ok(errors.some((e) => e.includes('answer must be one of')));
});

test('validateResponse rejects the bare "pending" default as a submission', () => {
  const errors = validateResponse({ answer: 'pending' });
  assert.ok(errors.some((e) => e.includes('answer must be one of')));
});

test('validateResponse requires a comment when declining', () => {
  const errors = validateResponse({ answer: 'exception', comment: '' });
  assert.ok(errors.includes('comment is required when declining (answer = exception)'));
});

test('validateResponse accepts a decline with a note', () => {
  const errors = validateResponse({ answer: 'exception', comment: 'Vendor has not completed SOC 2 renewal yet.' });
  assert.deepEqual(errors, []);
});

test('validateResponse rejects an over-long comment', () => {
  const errors = validateResponse({ answer: 'confirmed', comment: 'x'.repeat(2001) });
  assert.ok(errors.some((e) => e.includes('comment must be at most')));
});

// --- isOverdue ---

test('isOverdue is false when there is no due date', () => {
  assert.equal(isOverdue({ due_on: null }, '2026-12-17'), false);
});

test('isOverdue is false when the due date is today or in the future', () => {
  assert.equal(isOverdue({ due_on: '2026-12-17' }, '2026-12-17'), false);
  assert.equal(isOverdue({ due_on: '2026-12-18' }, '2026-12-17'), false);
});

test('isOverdue is true once the due date has passed', () => {
  assert.equal(isOverdue({ due_on: '2026-12-16' }, '2026-12-17'), true);
});
