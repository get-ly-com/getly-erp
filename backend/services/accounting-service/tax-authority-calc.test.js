// Tests for the tax authority integration framework's pure helpers: connector/submission input
// validation, result normalization and retry eligibility. No database, no network.
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  normalizeJurisdiction,
  normalizeName,
  normalizeTaxType,
  normalizeAuthMethod,
  normalizeNotes,
  normalizeConnectorInput,
  normalizeSyncStatus,
  normalizeSubmissionType,
  normalizePeriod,
  normalizeSubmissionInput,
  normalizeResponseReference,
  normalizeResponseMessage,
  normalizeResultInput,
  canRetry,
  nextRetryCount,
} = require('./tax-authority-calc');

// ---------- jurisdiction / name / enums ----------

test('normalizeJurisdiction uppercases a valid 2-letter code', () => {
  assert.equal(normalizeJurisdiction('ae'), 'AE');
  assert.equal(normalizeJurisdiction(' gb '), 'GB');
});

test('normalizeJurisdiction rejects anything but a 2-letter code', () => {
  assert.throws(() => normalizeJurisdiction(''), /2-letter/);
  assert.throws(() => normalizeJurisdiction('ARE'), /2-letter/);
  assert.throws(() => normalizeJurisdiction('1A'), /2-letter/);
  assert.throws(() => normalizeJurisdiction(null), /2-letter/);
});

test('normalizeName trims and caps length', () => {
  assert.equal(normalizeName('  FTA UAE VAT  '), 'FTA UAE VAT');
  assert.throws(() => normalizeName(''), /required/);
  assert.throws(() => normalizeName('x'.repeat(121)), /required/);
});

test('normalizeTaxType accepts only known values', () => {
  assert.equal(normalizeTaxType('vat'), 'vat');
  assert.throws(() => normalizeTaxType('sales_tax'), /tax_type must be/);
  assert.throws(() => normalizeTaxType(undefined), /tax_type must be/);
});

test('normalizeAuthMethod defaults to api_key and rejects unknown values', () => {
  assert.equal(normalizeAuthMethod(undefined), 'api_key');
  assert.equal(normalizeAuthMethod(''), 'api_key');
  assert.equal(normalizeAuthMethod('oauth2'), 'oauth2');
  assert.throws(() => normalizeAuthMethod('password'), /auth_method must be/);
});

test('normalizeNotes allows blank and caps length', () => {
  assert.equal(normalizeNotes(undefined), null);
  assert.equal(normalizeNotes('  hi  '), 'hi');
  assert.throws(() => normalizeNotes('x'.repeat(2001)), /limited to/);
});

test('normalizeSyncStatus accepts only known values', () => {
  assert.equal(normalizeSyncStatus('pending'), 'pending');
  assert.throws(() => normalizeSyncStatus('syncing'), /last_sync_status must be/);
});

// ---------- connector input ----------

test('normalizeConnectorInput builds a clean record from a full request body', () => {
  const result = normalizeConnectorInput({
    name: 'FTA UAE VAT',
    jurisdiction: 'ae',
    tax_type: 'vat',
    auth_method: 'certificate',
    credentials_configured: true,
    enabled: true,
    notes: 'Primary connector',
  });
  assert.deepEqual(result, {
    name: 'FTA UAE VAT',
    jurisdiction: 'AE',
    tax_type: 'vat',
    auth_method: 'certificate',
    credentials_configured: true,
    enabled: true,
    notes: 'Primary connector',
  });
});

test('normalizeConnectorInput defaults optional fields and coerces booleans', () => {
  const result = normalizeConnectorInput({ name: 'HMRC VAT', jurisdiction: 'GB', tax_type: 'vat' });
  assert.equal(result.auth_method, 'api_key');
  assert.equal(result.credentials_configured, false);
  assert.equal(result.enabled, false);
  assert.equal(result.notes, null);
});

test('normalizeConnectorInput rejects a bad jurisdiction even with everything else valid', () => {
  assert.throws(() => normalizeConnectorInput({ name: 'x', jurisdiction: 'USA', tax_type: 'vat' }), /2-letter/);
});

// ---------- submission input ----------

test('normalizePeriod accepts a valid range', () => {
  assert.deepEqual(normalizePeriod('2026-01-01', '2026-03-31'), { period_from: '2026-01-01', period_to: '2026-03-31' });
});

test('normalizePeriod rejects malformed dates and an inverted range', () => {
  assert.throws(() => normalizePeriod('2026/01/01', '2026-03-31'), /YYYY-MM-DD/);
  assert.throws(() => normalizePeriod('2026-01-01', ''), /YYYY-MM-DD/);
  assert.throws(() => normalizePeriod('2026-03-31', '2026-01-01'), /cannot be before/);
});

test('normalizeSubmissionType accepts only known values', () => {
  assert.equal(normalizeSubmissionType('vat_return'), 'vat_return');
  assert.throws(() => normalizeSubmissionType('income_tax'), /submission_type must be/);
});

test('normalizeSubmissionInput builds a clean, pending-shaped record', () => {
  const result = normalizeSubmissionInput({
    submission_type: 'vat_return',
    period_from: '2026-01-01',
    period_to: '2026-03-31',
    payload_snapshot: { net_vat_due: 1200.5 },
  });
  assert.deepEqual(result, {
    submission_type: 'vat_return',
    period_from: '2026-01-01',
    period_to: '2026-03-31',
    payload_snapshot: { net_vat_due: 1200.5 },
  });
});

test('normalizeSubmissionInput defaults payload_snapshot to null', () => {
  const result = normalizeSubmissionInput({ submission_type: 'gst_return', period_from: '2026-01-01', period_to: '2026-01-31' });
  assert.equal(result.payload_snapshot, null);
});

// ---------- result reporting ----------

test('normalizeResponseReference and normalizeResponseMessage trim, allow blank, and cap length', () => {
  assert.equal(normalizeResponseReference('  REF-1  '), 'REF-1');
  assert.equal(normalizeResponseReference(''), null);
  assert.throws(() => normalizeResponseReference('x'.repeat(201)), /limited to/);
  assert.equal(normalizeResponseMessage('  ok  '), 'ok');
  assert.throws(() => normalizeResponseMessage('x'.repeat(2001)), /limited to/);
});

test('normalizeResultInput accepts a terminal status with an optional reference/message', () => {
  const result = normalizeResultInput({ status: 'accepted', response_reference: 'FTA-REF-99', response_message: 'Filed' });
  assert.deepEqual(result, { status: 'accepted', response_reference: 'FTA-REF-99', response_message: 'Filed' });
});

test('normalizeResultInput rejects anything but accepted/rejected/failed', () => {
  assert.throws(() => normalizeResultInput({ status: 'pending' }), /status must be/);
  assert.throws(() => normalizeResultInput({ status: 'submitted' }), /status must be/);
  assert.throws(() => normalizeResultInput({}), /status must be/);
});

// ---------- retry ----------

test('canRetry is true only for pending or failed submissions', () => {
  assert.equal(canRetry({ status: 'pending' }), true);
  assert.equal(canRetry({ status: 'failed' }), true);
  assert.equal(canRetry({ status: 'accepted' }), false);
  assert.equal(canRetry({ status: 'rejected' }), false);
  assert.equal(canRetry({ status: 'submitted' }), false);
  assert.equal(canRetry(null), false);
});

test('nextRetryCount increments and caps at a sane ceiling', () => {
  assert.equal(nextRetryCount(0), 1);
  assert.equal(nextRetryCount(undefined), 1);
  assert.equal(nextRetryCount(4), 5);
  assert.throws(() => nextRetryCount(1000), /too many times/);
});
