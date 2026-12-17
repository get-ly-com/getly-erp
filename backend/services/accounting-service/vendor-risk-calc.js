// Vendor risk assessment (Vendor Management gap register, MEDIUM priority).
//
// There is no new calc here, by design: grc.vendor_profiles / grc.vendor_assessments /
// grc.vendor_evidence / grc.vendor_findings / grc.vendor_actions and the deterministic
// rule functions grc.vendor_tier, grc.vendor_review_months, grc.vendor_rating_of and
// grc.vendor_risk already implement this feature end to end in the database (criticality +
// data-access tiering, SOC2/ISO27001/DPA/insurance evidence with expiry tracking, findings,
// remediation actions, review cycles) -- no AI/ML, already deterministic rules. What was
// missing was an API route layer exposing it, which is what vendor-risk.js adds.
//
// This file only holds client-side input validation (so the API returns a friendly 400
// before a round trip to the database) and a pure-JS mirror of the three deterministic
// rule functions, so they can be unit tested without a live database connection. The
// database functions remain the source of truth and re-validate independently.

const EVIDENCE_KINDS = ['soc2_type1', 'soc2_type2', 'iso27001', 'dpa', 'pen_test', 'insurance', 'other'];
const CRITICALITIES = ['low', 'medium', 'high', 'critical'];
const DATA_ACCESS_LEVELS = ['none', 'internal', 'personal', 'special'];
const PROFILE_STATUSES = ['active', 'offboarded'];
const REVIEW_MONTH_CHOICES = [3, 6, 12, 24];
const FINDING_SEVERITIES = ['low', 'medium', 'high', 'critical'];
const FINDING_STATUSES = ['open', 'in_progress', 'resolved', 'accepted'];
const ACTION_STATUSES = ['open', 'in_progress', 'done'];
const ASSESSMENT_METHODS = ['manual', 'portal'];
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/i;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

class VendorRiskError extends Error {
  constructor(message, status = 400) {
    super(message);
    this.status = status;
  }
}

function requireId(value, label) {
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value || '')) {
    throw new VendorRiskError(`Choose ${label}`);
  }
  return value;
}

function optionalDate(value, label) {
  if (value === undefined || value === null || value === '') return null;
  if (!DATE.test(String(value))) throw new VendorRiskError(`${label} must be a date (YYYY-MM-DD)`);
  return value;
}

// Mirrors grc.vendor_tier(criticality, access) -- pure, deterministic, no I/O.
function vendorTier(criticality, access) {
  if (criticality === 'critical' || access === 'special' || (criticality === 'high' && access === 'personal')) return 'high';
  if (['high', 'medium'].includes(criticality) || access === 'personal') return 'medium';
  return 'low';
}

// Mirrors grc.vendor_review_months(criticality, access, rating, override).
function vendorReviewMonths(criticality, access, rating, override) {
  const base = Number.isInteger(override) ? override : { high: 6, medium: 12, low: 24 }[vendorTier(criticality, access)];
  return ['high', 'critical'].includes(rating) ? Math.min(base, 6) : base;
}

// Mirrors grc.vendor_rating_of(score).
function vendorRatingOf(score) {
  if (score === null || score === undefined) return null;
  if (score >= 85) return 'low';
  if (score >= 70) return 'medium';
  if (score >= 50) return 'high';
  return 'critical';
}

function validateProfileInput(data = {}) {
  const criticality = data.criticality || 'medium';
  const dataAccess = data.data_access || 'none';
  const status = data.status || 'active';
  if (!CRITICALITIES.includes(criticality)) throw new VendorRiskError('Choose how critical the supplier is');
  if (!DATA_ACCESS_LEVELS.includes(dataAccess)) throw new VendorRiskError('Choose what data the supplier can reach');
  if (!PROFILE_STATUSES.includes(status)) throw new VendorRiskError('Choose a status');
  if (data.review_months !== undefined && data.review_months !== null && data.review_months !== ''
      && !REVIEW_MONTH_CHOICES.includes(Number(data.review_months))) {
    throw new VendorRiskError('Choose a review frequency');
  }
  if (data.contact_email && !EMAIL.test(data.contact_email)) throw new VendorRiskError('Enter a valid email address');
  optionalDate(data.last_reviewed_on, 'The last review date');
  return data;
}

function validateEvidenceInput(data = {}) {
  const kind = data.kind || 'other';
  if (!EVIDENCE_KINDS.includes(kind)) throw new VendorRiskError('Choose the kind of evidence');
  const issuedOn = optionalDate(data.issued_on, 'The issue date');
  const expiresOn = optionalDate(data.expires_on, 'The expiry date');
  if (issuedOn && expiresOn && expiresOn < issuedOn) throw new VendorRiskError('The expiry date must be after the issue date');
  if (!data.profile_id) throw new VendorRiskError('Choose a supplier');
  return data;
}

function validateFindingInput(data = {}) {
  const title = String(data.title || '').trim();
  const severity = data.severity || 'medium';
  const status = data.status || 'open';
  if (title.length < 1 || title.length > 300) throw new VendorRiskError('Describe the finding in up to 300 characters');
  if (!FINDING_SEVERITIES.includes(severity)) throw new VendorRiskError('Choose a severity');
  if (!FINDING_STATUSES.includes(status)) throw new VendorRiskError('Choose a status');
  if (!data.profile_id) throw new VendorRiskError('Choose a supplier');
  return data;
}

function validateActionInput(data = {}) {
  const title = String(data.title || '').trim();
  const status = data.status || 'open';
  if (title.length < 1 || title.length > 300) throw new VendorRiskError('Describe the action in up to 300 characters');
  if (!ACTION_STATUSES.includes(status)) throw new VendorRiskError('Choose a status');
  if (!data.finding_id) throw new VendorRiskError('Choose a finding');
  return data;
}

function validateAssessmentInput(data = {}) {
  const method = data.method || 'manual';
  if (!ASSESSMENT_METHODS.includes(method)) throw new VendorRiskError('Choose how the supplier will answer');
  if (data.contact_email && !EMAIL.test(data.contact_email)) throw new VendorRiskError('Enter a valid email address');
  optionalDate(data.due_on, 'The due date');
  return data;
}

module.exports = {
  VendorRiskError,
  requireId,
  optionalDate,
  vendorTier,
  vendorReviewMonths,
  vendorRatingOf,
  validateProfileInput,
  validateEvidenceInput,
  validateFindingInput,
  validateActionInput,
  validateAssessmentInput,
  EVIDENCE_KINDS,
  CRITICALITIES,
  DATA_ACCESS_LEVELS,
  PROFILE_STATUSES,
  FINDING_SEVERITIES,
  FINDING_STATUSES,
  ACTION_STATUSES,
  ASSESSMENT_METHODS
};
