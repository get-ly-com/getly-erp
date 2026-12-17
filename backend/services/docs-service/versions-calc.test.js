// Run: node --test versions-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./versions-calc');

const throws400 = (fn, pattern) => assert.throws(fn, (error) => error.status === 400 && pattern.test(error.message));

test('validateUploadStart rejects a missing name', () => {
  throws400(() => calc.validateUploadStart({ size: 100 }), /name/i);
  throws400(() => calc.validateUploadStart({ name: '   ', size: 100 }), /name/i);
});

test('validateUploadStart rejects a size outside 1..20MB', () => {
  throws400(() => calc.validateUploadStart({ name: 'a.pdf', size: 0 }), /20 MB/i);
  throws400(() => calc.validateUploadStart({ name: 'a.pdf', size: -5 }), /20 MB/i);
  throws400(() => calc.validateUploadStart({ name: 'a.pdf', size: 21 * 1024 * 1024 }), /20 MB/i);
  throws400(() => calc.validateUploadStart({ name: 'a.pdf', size: 1.5 }), /20 MB/i);
});

test('validateUploadStart accepts a valid name and size', () => {
  const result = calc.validateUploadStart({ name: '  contract.pdf  ', size: 1024 });
  assert.equal(result.name, 'contract.pdf');
  assert.equal(result.size, 1024);
  assert.equal(result.request_id, undefined);
});

test('validateUploadFinish passes through only the recognised, trimmed fields', () => {
  const result = calc.validateUploadFinish({
    document_id: '11111111-1111-1111-1111-111111111111',
    name: '  v2.pdf  ',
    note: '  Fixed the typo  ',
    tags: ['  invoice  ', 'q4'],
    extra_field: 'ignored'
  });
  assert.equal(result.document_id, '11111111-1111-1111-1111-111111111111');
  assert.equal(result.name, 'v2.pdf');
  assert.equal(result.note, 'Fixed the typo');
  assert.deepEqual(result.tags, ['invoice', 'q4']);
  assert.equal(result.extra_field, undefined);
});

test('validateUploadFinish leaves document_id undefined for a brand new document', () => {
  const result = calc.validateUploadFinish({ name: 'new.pdf' });
  assert.equal(result.document_id, undefined);
});

test('validateApprovers rejects zero or more than 10 approvers', () => {
  throws400(() => calc.validateApprovers([]), /1 to 10/i);
  throws400(() => calc.validateApprovers(Array.from({ length: 11 }, (_, i) => `u${i}`)), /1 to 10/i);
});

test('validateApprovers rejects a duplicate approver', () => {
  throws400(() => calc.validateApprovers(['u1', 'u1']), /once/i);
});

test('validateApprovers accepts 1 to 10 distinct approvers', () => {
  assert.deepEqual(calc.validateApprovers(['u1', 'u2']), ['u1', 'u2']);
});

test('validateApprovalDecision requires a note when rejecting', () => {
  throws400(() => calc.validateApprovalDecision({ approve: false }), /what needs to change/i);
  throws400(() => calc.validateApprovalDecision({ approve: false, note: '   ' }), /what needs to change/i);
});

test('validateApprovalDecision allows approving with no note', () => {
  assert.deepEqual(calc.validateApprovalDecision({ approve: true }), { approve: true, note: undefined });
});

test('validateApprovalDecision trims and caps a rejection note at 1000 characters', () => {
  const long = `  ${'a'.repeat(1100)}  `;
  const result = calc.validateApprovalDecision({ approve: false, note: long });
  assert.equal(result.note.length, 1000);
});
