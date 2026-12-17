// Pure helpers for the tax authority integration framework: validating connector registrations and
// submission records before they ever reach the database. No database or network calls here, so
// these are fully unit-testable. This module never talks to a government API - see tax-authority.js
// and migration 6357 for why.

const MAX_NAME = 120;
const MAX_NOTES = 2000;
const MAX_RESPONSE_REFERENCE = 200;
const MAX_RESPONSE_MESSAGE = 2000;
const MAX_RETRY_COUNT = 1000;

const JURISDICTION = /^[A-Z]{2}$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

const TAX_TYPES = ['vat', 'gst', 'corporate_tax', 'withholding_tax', 'other'];
const AUTH_METHODS = ['api_key', 'oauth2', 'certificate', 'manual'];
const SYNC_STATUSES = ['never_synced', 'pending', 'success', 'failed'];
const SUBMISSION_TYPES = ['vat_return', 'gst_return', 'corporate_tax', 'withholding_tax', 'other'];
const SUBMISSION_STATUSES = ['pending', 'submitted', 'accepted', 'rejected', 'failed'];
// A result a real connector would report back for a submission that has left "pending".
const RESULT_STATUSES = ['accepted', 'rejected', 'failed'];

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

function normalizeJurisdiction(value) {
  const code = String(value || '').trim().toUpperCase();
  if (!JURISDICTION.test(code)) throw badRequest('jurisdiction must be a 2-letter country code');
  return code;
}

function normalizeName(value) {
  const name = String(value || '').trim();
  if (!name || name.length > MAX_NAME) throw badRequest(`name is required, up to ${MAX_NAME} characters`);
  return name;
}

function normalizeTaxType(value) {
  if (!TAX_TYPES.includes(value)) throw badRequest(`tax_type must be one of: ${TAX_TYPES.join(', ')}`);
  return value;
}

function normalizeAuthMethod(value) {
  const method = value === undefined || value === null || value === '' ? 'api_key' : value;
  if (!AUTH_METHODS.includes(method)) throw badRequest(`auth_method must be one of: ${AUTH_METHODS.join(', ')}`);
  return method;
}

function normalizeNotes(value) {
  if (value === undefined || value === null || value === '') return null;
  const notes = String(value).trim();
  if (notes.length > MAX_NOTES) throw badRequest(`notes is limited to ${MAX_NOTES} characters`);
  return notes;
}

// Fields accepted when registering (or editing) a connector. Never a credential value.
function normalizeConnectorInput(body) {
  return {
    name: normalizeName(body?.name),
    jurisdiction: normalizeJurisdiction(body?.jurisdiction),
    tax_type: normalizeTaxType(body?.tax_type),
    auth_method: normalizeAuthMethod(body?.auth_method),
    credentials_configured: Boolean(body?.credentials_configured),
    enabled: Boolean(body?.enabled),
    notes: normalizeNotes(body?.notes),
  };
}

function normalizeSyncStatus(value) {
  if (!SYNC_STATUSES.includes(value)) throw badRequest(`last_sync_status must be one of: ${SYNC_STATUSES.join(', ')}`);
  return value;
}

function normalizeSubmissionType(value) {
  if (!SUBMISSION_TYPES.includes(value)) throw badRequest(`submission_type must be one of: ${SUBMISSION_TYPES.join(', ')}`);
  return value;
}

function normalizePeriod(periodFrom, periodTo) {
  if (!DATE.test(periodFrom || '') || !DATE.test(periodTo || '')) {
    throw badRequest('period_from and period_to must be dates in YYYY-MM-DD form');
  }
  if (periodTo < periodFrom) throw badRequest('period_to cannot be before period_from');
  return { period_from: periodFrom, period_to: periodTo };
}

// What a connector would be asked to send: queued as pending, never submitted by this call itself.
function normalizeSubmissionInput(body) {
  const { period_from, period_to } = normalizePeriod(body?.period_from, body?.period_to);
  return {
    submission_type: normalizeSubmissionType(body?.submission_type),
    period_from,
    period_to,
    payload_snapshot: body?.payload_snapshot ?? null,
  };
}

function normalizeResponseReference(value) {
  if (value === undefined || value === null || value === '') return null;
  const reference = String(value).trim();
  if (reference.length > MAX_RESPONSE_REFERENCE) throw badRequest(`response_reference is limited to ${MAX_RESPONSE_REFERENCE} characters`);
  return reference;
}

function normalizeResponseMessage(value) {
  if (value === undefined || value === null || value === '') return null;
  const message = String(value).trim();
  if (message.length > MAX_RESPONSE_MESSAGE) throw badRequest(`response_message is limited to ${MAX_RESPONSE_MESSAGE} characters`);
  return message;
}

// The result a real connector reports back once it has actually called the authority's API.
function normalizeResultInput(body) {
  if (!RESULT_STATUSES.includes(body?.status)) throw badRequest(`status must be one of: ${RESULT_STATUSES.join(', ')}`);
  return {
    status: body.status,
    response_reference: normalizeResponseReference(body.response_reference),
    response_message: normalizeResponseMessage(body.response_message),
  };
}

// A submission can only move forward from pending (queued) or failed (a prior attempt that didn't
// land); accepted/rejected are terminal and shouldn't be retried or re-resulted over.
function canRetry(submission) {
  return Boolean(submission) && ['pending', 'failed'].includes(submission.status);
}

function nextRetryCount(currentRetryCount) {
  const count = Number(currentRetryCount) || 0;
  if (count >= MAX_RETRY_COUNT) throw badRequest('That submission has been retried too many times');
  return count + 1;
}

module.exports = {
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
  TAX_TYPES,
  AUTH_METHODS,
  SYNC_STATUSES,
  SUBMISSION_TYPES,
  SUBMISSION_STATUSES,
  RESULT_STATUSES,
};
