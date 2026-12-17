const test = require('node:test');
const assert = require('node:assert/strict');
const {
  SupplierQualityError,
  requireId,
  optionalDate,
  requiredDate,
  validateCapaInput,
  validateCapaUpdate,
  validateAuditInput
} = require('./supplier-quality-calc');

const VENDOR = '11111111-1111-1111-1111-111111111111';

// --- requireId ---

test('requireId accepts a well-formed uuid', () => {
  assert.equal(requireId(VENDOR, 'a supplier'), VENDOR);
});

test('requireId rejects a missing or malformed id', () => {
  assert.throws(() => requireId('nope', 'a supplier'), SupplierQualityError);
  assert.throws(() => requireId(undefined, 'a supplier'), SupplierQualityError);
});

// --- dates ---

test('optionalDate passes through a well-formed date and rejects a bad one', () => {
  assert.equal(optionalDate('2026-01-15', 'x'), '2026-01-15');
  assert.equal(optionalDate(null, 'x'), null);
  assert.equal(optionalDate('', 'x'), null);
  assert.throws(() => optionalDate('15/01/2026', 'x'), SupplierQualityError);
});

test('requiredDate rejects an absent date', () => {
  assert.throws(() => requiredDate(null, 'The audit date'), SupplierQualityError);
  assert.equal(requiredDate('2026-03-01', 'x'), '2026-03-01');
});

// --- validateCapaInput ---

test('validateCapaInput requires a supplier', () => {
  assert.throws(() => validateCapaInput({ title: 'Cracked housings on receipt' }), SupplierQualityError);
});

test('validateCapaInput requires a non-empty title', () => {
  assert.throws(() => validateCapaInput({ vendor_id: VENDOR, title: '' }), SupplierQualityError);
  assert.throws(() => validateCapaInput({ vendor_id: VENDOR, title: 'x'.repeat(201) }), SupplierQualityError);
});

test('validateCapaInput rejects an unknown source, severity or status', () => {
  assert.throws(() => validateCapaInput({ vendor_id: VENDOR, title: 'Bad batch', source: 'rumor' }), SupplierQualityError);
  assert.throws(() => validateCapaInput({ vendor_id: VENDOR, title: 'Bad batch', severity: 'extreme' }), SupplierQualityError);
  assert.throws(() => validateCapaInput({ vendor_id: VENDOR, title: 'Bad batch', status: 'archived' }), SupplierQualityError);
});

test('validateCapaInput defaults source, severity and status, and trims the title', () => {
  const row = validateCapaInput({ vendor_id: VENDOR, title: '  Cracked housings  ' });
  assert.equal(row.title, 'Cracked housings');
  assert.equal(row.source, 'other');
  assert.equal(row.severity, 'medium');
  assert.equal(row.status, 'open');
  assert.equal(row.owner_id, null);
});

test('validateCapaInput accepts a full, valid payload', () => {
  const row = validateCapaInput({
    vendor_id: VENDOR,
    title: 'Cracked housings on receipt',
    source: 'receiving_rejection',
    severity: 'high',
    status: 'investigating',
    description: 'Found on 12 of 50 units',
    root_cause: 'Packing material failure',
    corrective_action: 'Switch to foam inserts',
    preventive_action: 'Add incoming check',
    due_on: '2026-02-01',
    owner_id: VENDOR
  });
  assert.equal(row.source, 'receiving_rejection');
  assert.equal(row.severity, 'high');
  assert.equal(row.due_on, '2026-02-01');
});

// --- validateCapaUpdate ---

test('validateCapaUpdate rejects an empty update', () => {
  assert.throws(() => validateCapaUpdate({}), SupplierQualityError);
});

test('validateCapaUpdate never touches vendor_id or source even if present', () => {
  const row = validateCapaUpdate({ status: 'closed', vendor_id: 'ignored', source: 'ignored' });
  assert.deepEqual(row, { status: 'closed' });
});

test('validateCapaUpdate rejects an unknown status', () => {
  assert.throws(() => validateCapaUpdate({ status: 'archived' }), SupplierQualityError);
});

test('validateCapaUpdate clears a due date when given an empty string', () => {
  const row = validateCapaUpdate({ due_on: '' });
  assert.equal(row.due_on, null);
});

// --- validateAuditInput ---

test('validateAuditInput requires a supplier and an audit date', () => {
  assert.throws(() => validateAuditInput({ audited_on: '2026-01-01' }), SupplierQualityError);
  assert.throws(() => validateAuditInput({ vendor_id: VENDOR }), SupplierQualityError);
});

test('validateAuditInput rejects an expiry date before the audit date', () => {
  assert.throws(() => validateAuditInput({
    vendor_id: VENDOR, audited_on: '2026-06-01', certificate_expires_on: '2026-01-01'
  }), SupplierQualityError);
});

test('validateAuditInput rejects an unknown result or an out-of-range score', () => {
  assert.throws(() => validateAuditInput({ vendor_id: VENDOR, audited_on: '2026-01-01', result: 'maybe' }), SupplierQualityError);
  assert.throws(() => validateAuditInput({ vendor_id: VENDOR, audited_on: '2026-01-01', score: 101 }), SupplierQualityError);
  assert.throws(() => validateAuditInput({ vendor_id: VENDOR, audited_on: '2026-01-01', score: -1 }), SupplierQualityError);
});

test('validateAuditInput defaults result to pass and rounds the score', () => {
  const row = validateAuditInput({ vendor_id: VENDOR, audited_on: '2026-01-01', score: 91.2345 });
  assert.equal(row.result, 'pass');
  assert.equal(row.score, 91.23);
});

test('validateAuditInput accepts a full, valid payload', () => {
  const row = validateAuditInput({
    vendor_id: VENDOR,
    audited_on: '2026-01-01',
    certificate_expires_on: '2027-01-01',
    auditor_name: 'Jane Doe',
    certification: 'ISO 9001:2015',
    score: 88,
    result: 'conditional',
    notes: 'Minor documentation gaps'
  });
  assert.equal(row.certification, 'ISO 9001:2015');
  assert.equal(row.result, 'conditional');
});
