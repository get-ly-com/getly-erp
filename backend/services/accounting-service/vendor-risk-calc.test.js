const test = require('node:test');
const assert = require('node:assert/strict');
const {
  VendorRiskError,
  requireId,
  vendorTier,
  vendorReviewMonths,
  vendorRatingOf,
  validateProfileInput,
  validateEvidenceInput,
  validateFindingInput,
  validateActionInput,
  validateAssessmentInput
} = require('./vendor-risk-calc');

// --- requireId ---

test('requireId accepts a well-formed uuid', () => {
  assert.equal(requireId('11111111-1111-1111-1111-111111111111', 'a thing'), '11111111-1111-1111-1111-111111111111');
});

test('requireId rejects a missing or malformed id', () => {
  assert.throws(() => requireId('', 'a thing'), VendorRiskError);
  assert.throws(() => requireId('not-a-uuid', 'a thing'), VendorRiskError);
  assert.throws(() => requireId(undefined, 'a thing'), VendorRiskError);
});

// --- vendorTier (mirrors grc.vendor_tier) ---

test('vendorTier is high when criticality is critical', () => {
  assert.equal(vendorTier('critical', 'none'), 'high');
});

test('vendorTier is high when data access is special, regardless of criticality', () => {
  assert.equal(vendorTier('low', 'special'), 'high');
});

test('vendorTier is high when criticality is high and access is personal', () => {
  assert.equal(vendorTier('high', 'personal'), 'high');
});

test('vendorTier is medium for high criticality with no special/personal access', () => {
  assert.equal(vendorTier('high', 'none'), 'medium');
});

test('vendorTier is medium when access is personal even at low criticality', () => {
  assert.equal(vendorTier('low', 'personal'), 'medium');
});

test('vendorTier is low for low criticality and no/internal access', () => {
  assert.equal(vendorTier('low', 'none'), 'low');
  assert.equal(vendorTier('low', 'internal'), 'low');
});

// --- vendorReviewMonths (mirrors grc.vendor_review_months) ---

test('vendorReviewMonths uses the tier default when no override is given', () => {
  assert.equal(vendorReviewMonths('critical', 'none', null, null), 6);
  assert.equal(vendorReviewMonths('medium', 'none', null, null), 12);
  assert.equal(vendorReviewMonths('low', 'none', null, null), 24);
});

test('vendorReviewMonths honours an override', () => {
  assert.equal(vendorReviewMonths('low', 'none', null, 3), 3);
});

test('vendorReviewMonths caps at 6 months when the rating is high or critical', () => {
  assert.equal(vendorReviewMonths('low', 'none', 'high', 24), 6);
  assert.equal(vendorReviewMonths('low', 'none', 'critical', null), 6);
});

test('vendorReviewMonths does not cap a low or medium rating', () => {
  assert.equal(vendorReviewMonths('low', 'none', 'low', null), 24);
});

// --- vendorRatingOf (mirrors grc.vendor_rating_of) ---

test('vendorRatingOf buckets scores into low/medium/high/critical', () => {
  assert.equal(vendorRatingOf(95), 'low');
  assert.equal(vendorRatingOf(85), 'low');
  assert.equal(vendorRatingOf(84), 'medium');
  assert.equal(vendorRatingOf(70), 'medium');
  assert.equal(vendorRatingOf(69), 'high');
  assert.equal(vendorRatingOf(50), 'high');
  assert.equal(vendorRatingOf(49), 'critical');
  assert.equal(vendorRatingOf(0), 'critical');
});

test('vendorRatingOf returns null for a null or undefined score', () => {
  assert.equal(vendorRatingOf(null), null);
  assert.equal(vendorRatingOf(undefined), null);
});

// --- validateProfileInput ---

test('validateProfileInput accepts a minimal valid profile', () => {
  assert.deepEqual(validateProfileInput({ vendor_id: 'v1' }), { vendor_id: 'v1' });
});

test('validateProfileInput rejects a bad criticality', () => {
  assert.throws(() => validateProfileInput({ criticality: 'extreme' }), VendorRiskError);
});

test('validateProfileInput rejects a bad data_access', () => {
  assert.throws(() => validateProfileInput({ data_access: 'everything' }), VendorRiskError);
});

test('validateProfileInput rejects a bad status', () => {
  assert.throws(() => validateProfileInput({ status: 'deleted' }), VendorRiskError);
});

test('validateProfileInput rejects a review_months outside the allowed set', () => {
  assert.throws(() => validateProfileInput({ review_months: 4 }), VendorRiskError);
});

test('validateProfileInput accepts an allowed review_months', () => {
  assert.doesNotThrow(() => validateProfileInput({ review_months: 6 }));
});

test('validateProfileInput rejects a malformed email', () => {
  assert.throws(() => validateProfileInput({ contact_email: 'not-an-email' }), VendorRiskError);
});

test('validateProfileInput rejects a future last_reviewed_on format error', () => {
  assert.throws(() => validateProfileInput({ last_reviewed_on: '15/01/2026' }), VendorRiskError);
});

// --- validateEvidenceInput ---

test('validateEvidenceInput accepts a known kind with a valid date range', () => {
  const data = { profile_id: 'p1', kind: 'insurance', issued_on: '2026-01-01', expires_on: '2027-01-01' };
  assert.deepEqual(validateEvidenceInput(data), data);
});

test('validateEvidenceInput rejects an unknown kind', () => {
  assert.throws(() => validateEvidenceInput({ profile_id: 'p1', kind: 'bogus' }), VendorRiskError);
});

test('validateEvidenceInput rejects expires_on before issued_on', () => {
  assert.throws(() => validateEvidenceInput({ profile_id: 'p1', issued_on: '2026-06-01', expires_on: '2026-01-01' }), VendorRiskError);
});

test('validateEvidenceInput requires a profile', () => {
  assert.throws(() => validateEvidenceInput({ kind: 'dpa' }), VendorRiskError);
});

// --- validateFindingInput ---

test('validateFindingInput accepts a well-formed finding', () => {
  const data = { profile_id: 'p1', title: 'Missing SOC2 report', severity: 'high', status: 'open' };
  assert.deepEqual(validateFindingInput(data), data);
});

test('validateFindingInput rejects an empty title', () => {
  assert.throws(() => validateFindingInput({ profile_id: 'p1', title: '' }), VendorRiskError);
});

test('validateFindingInput rejects a bad severity', () => {
  assert.throws(() => validateFindingInput({ profile_id: 'p1', title: 'x', severity: 'extreme' }), VendorRiskError);
});

test('validateFindingInput requires a profile', () => {
  assert.throws(() => validateFindingInput({ title: 'x' }), VendorRiskError);
});

// --- validateActionInput ---

test('validateActionInput accepts a well-formed action', () => {
  const data = { finding_id: 'f1', title: 'Renew certificate', status: 'open' };
  assert.deepEqual(validateActionInput(data), data);
});

test('validateActionInput rejects a bad status', () => {
  assert.throws(() => validateActionInput({ finding_id: 'f1', title: 'x', status: 'archived' }), VendorRiskError);
});

test('validateActionInput requires a finding', () => {
  assert.throws(() => validateActionInput({ title: 'x' }), VendorRiskError);
});

// --- validateAssessmentInput ---

test('validateAssessmentInput accepts manual and portal methods', () => {
  assert.doesNotThrow(() => validateAssessmentInput({ method: 'manual' }));
  assert.doesNotThrow(() => validateAssessmentInput({ method: 'portal' }));
});

test('validateAssessmentInput rejects an unknown method', () => {
  assert.throws(() => validateAssessmentInput({ method: 'email' }), VendorRiskError);
});

test('validateAssessmentInput rejects a malformed contact email', () => {
  assert.throws(() => validateAssessmentInput({ contact_email: 'nope' }), VendorRiskError);
});
