// Pure helpers for the vendor-facing supplier portal: access-token hashing, line-item totals and
// expiry maths. No database or network calls here, so these are fully unit-testable.
const crypto = require('crypto');

const RAW_BYTES = 32;
const MIN_TOKEN_LENGTH = 32;
const MAX_EXPIRY_DAYS = 365;
const DAY_MS = 86400000;
const MAX_LINE_ITEMS = 200;
const MAX_DESCRIPTION = 200;
const MAX_NOTE = 2000;
const MAX_VENDOR_REF = 60;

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

// Vendor-submitted line items are simple (description, quantity, price): no chart-of-accounts
// knowledge is expected from an outside vendor. The total here is what accounting.vendor_portal_submissions
// stores; it is recomputed from the lines, never trusted from the client.
function normalizeSubmittedLines(lineItems) {
  if (!Array.isArray(lineItems) || lineItems.length === 0) throw badRequest('Add at least one line item');
  if (lineItems.length > MAX_LINE_ITEMS) throw badRequest(`At most ${MAX_LINE_ITEMS} line items`);

  let amount = 0;
  const lines = lineItems.map((raw) => {
    const description = typeof raw?.description === 'string' ? raw.description.trim() : '';
    const quantity = Number(raw?.quantity);
    const unitPrice = Number(raw?.unit_price);
    if (!description || description.length > MAX_DESCRIPTION) {
      throw badRequest(`Each line needs a description up to ${MAX_DESCRIPTION} characters`);
    }
    if (!Number.isFinite(quantity) || quantity <= 0) throw badRequest('Each line needs a quantity above zero');
    if (!Number.isFinite(unitPrice) || unitPrice < 0) throw badRequest('Each line needs a unit price');
    const lineTotal = Math.round(quantity * unitPrice * 100) / 100;
    amount = Math.round((amount + lineTotal) * 100) / 100;
    return { description, quantity, unit_price: unitPrice, amount: lineTotal };
  });

  if (!(amount > 0)) throw badRequest('The invoice total must be above zero');
  return { lines, amount };
}

function normalizeVendorRef(value) {
  if (value === undefined || value === null || value === '') return null;
  const ref = String(value).trim();
  if (ref.length > MAX_VENDOR_REF) throw badRequest(`Your invoice number is limited to ${MAX_VENDOR_REF} characters`);
  return ref;
}

function normalizeNote(value, label = 'Note') {
  if (value === undefined || value === null || value === '') return null;
  const note = String(value).trim();
  if (note.length > MAX_NOTE) throw badRequest(`${label} is limited to ${MAX_NOTE} characters`);
  return note;
}

function normalizeMessageBody(value) {
  const body = typeof value === 'string' ? value.trim() : '';
  if (!body) throw badRequest('Message cannot be empty');
  if (body.length > MAX_NOTE) throw badRequest(`Messages are limited to ${MAX_NOTE} characters`);
  return body;
}

module.exports = {
  generateRawToken,
  hashToken,
  expiryFromDays,
  isTokenUsable,
  normalizeSubmittedLines,
  normalizeVendorRef,
  normalizeNote,
  normalizeMessageBody,
  MAX_EXPIRY_DAYS,
  MIN_TOKEN_LENGTH,
};
