// Pure helpers for the customer-facing AR self-service portal: access-token hashing, expiry maths
// and message validation. Mirrors supplier-portal-calc.js exactly (same token shape, same limits) so
// the two portals stay interchangeable in behaviour. No database or network calls here, so these are
// fully unit-testable.
const crypto = require('crypto');

const RAW_BYTES = 32;
const MIN_TOKEN_LENGTH = 32;
const MAX_EXPIRY_DAYS = 365;
const DAY_MS = 86400000;
const MAX_NOTE = 2000;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

// A fresh, unguessable raw token. Only returned to the caller once; never stored.
function generateRawToken() {
  return crypto.randomBytes(RAW_BYTES).toString('hex');
}

// What is stored (and what every later lookup is keyed on). Never store the raw token itself.
function hashToken(rawToken) {
  if (typeof rawToken !== 'string' || rawToken.trim().length < MIN_TOKEN_LENGTH) {
    throw badRequest('That access link is not valid');
  }
  return crypto.createHash('sha256').update(rawToken, 'utf8').digest('hex');
}

// Days from now (as a whole number, 1-365) to an expiry Date.
function expiryFromDays(days, now = new Date()) {
  const whole = Number(days);
  if (!Number.isInteger(whole) || whole < 1 || whole > MAX_EXPIRY_DAYS) {
    throw badRequest(`Days must be a whole number from 1 to ${MAX_EXPIRY_DAYS}`);
  }
  return new Date(now.getTime() + whole * DAY_MS);
}

function isTokenUsable(tokenRow, now = new Date()) {
  if (!tokenRow) return false;
  if (tokenRow.revoked_at) return false;
  const expires = new Date(tokenRow.expires_at);
  return expires.getTime() > now.getTime();
}

function normalizeMessageBody(value) {
  const body = typeof value === 'string' ? value.trim() : '';
  if (!body) throw badRequest('Message cannot be empty');
  if (body.length > MAX_NOTE) throw badRequest(`Messages are limited to ${MAX_NOTE} characters`);
  return body;
}

// Balance due on one invoice row from accounting.customer_portal_invoices (base_amount minus
// whatever of base_settled is a payment rather than a credit note). Clamped to zero: a slightly
// over-settled invoice (rounding, an overpayment not yet refunded) is never shown as a negative due.
function invoiceBalance(row) {
  const amount = Number(row?.base_amount) || 0;
  const settled = Number(row?.base_settled) || 0;
  return Math.max(0, Math.round((amount - settled) * 100) / 100);
}

module.exports = {
  generateRawToken,
  hashToken,
  expiryFromDays,
  isTokenUsable,
  normalizeMessageBody,
  invoiceBalance,
  MAX_EXPIRY_DAYS,
  MIN_TOKEN_LENGTH,
};
