// Pure logic for vendor purchase contracts (procurement gap register, MEDIUM priority, migration 6372).
// procure.purchase_contracts already stores vendor contract terms (value_cap, notice_days, auto_renews)
// and procure.purchase_contracts_list() already flags a contract 'ending_soon' when it is inside its own
// notice window. What was missing was proactive renewal/notice-window alerting (migration 6372's
// procure.purchase_contract_alerts()) and any HTTP route for procurement at all. This module holds the
// pure renewal-window math so it can be unit tested without a database; the route in
// ./procurement-contracts.js applies it to rows read from procure.purchase_contracts_list().
// No database access here. Dates are calendar days in YYYY-MM-DD form, compared as whole days (UTC).

const DAY_MS = 86400000;
const DATE_PATTERN = /^\d{4}-\d{2}-\d{2}$/;
const DEFAULT_NOTICE_DAYS = 30;
const MAX_NOTICE_DAYS = 365;
const MAX_VALUE_CAP_DIGITS = 'value_cap must be a positive number';

function parseDay(value, label) {
  if (typeof value !== 'string' || !DATE_PATTERN.test(value)) {
    throw new Error(`${label} must be YYYY-MM-DD`);
  }
  const [year, month, day] = value.split('-').map(Number);
  const ms = Date.UTC(year, month - 1, day);
  const date = new Date(ms);
  if (date.getUTCFullYear() !== year || date.getUTCMonth() !== month - 1 || date.getUTCDate() !== day) {
    throw new Error(`${label} must be YYYY-MM-DD`);
  }
  return ms / DAY_MS;
}

function parseAsOf(value, today) {
  const asOf = value === undefined || value === null || value === '' ? today : value;
  try {
    parseDay(asOf, 'as_of');
  } catch {
    throw new Error('as_of must be YYYY-MM-DD');
  }
  return asOf;
}

// Renewal/notice-window status for one contract, as of a given day.
// - 'ended': the workflow status already says so, or the end date has passed and the contract does not
//   auto-renew (the alert sweep will set status='ended' for the latter).
// - 'notice_missed': the end date has passed, the contract auto-renews, so nothing ended it, but the
//   notice window to stop the renewal has already closed without anyone being told while it was open.
// - 'ending_soon': still active, and within its own notice_days of the end date.
// - 'active': still active and outside its notice window.
function renewalStatus(contract, asOf) {
  const asOfDay = parseDay(asOf, 'as_of');
  if (contract.status === 'ended') return { flag: 'ended', days_left: null };
  const endDay = parseDay(contract.end_date, 'end_date');
  const daysLeft = endDay - asOfDay;
  const noticeDays = Number.isInteger(contract.notice_days) ? contract.notice_days : DEFAULT_NOTICE_DAYS;
  if (daysLeft < 0) {
    return contract.auto_renews
      ? { flag: 'notice_missed', days_left: daysLeft }
      : { flag: 'ended', days_left: daysLeft };
  }
  if (daysLeft <= noticeDays) return { flag: 'ending_soon', days_left: daysLeft };
  return { flag: 'active', days_left: daysLeft };
}

const RENEWAL_ORDER = ['notice_missed', 'ending_soon', 'ended', 'active'];

function byUrgency(a, b) {
  const order = RENEWAL_ORDER.indexOf(a.flag) - RENEWAL_ORDER.indexOf(b.flag);
  if (order !== 0) return order;
  return (a.days_left ?? 0) - (b.days_left ?? 0);
}

// Buckets every contract by renewal urgency, each row annotated with its flag and days_left.
// `notice_missed` and `ending_soon` are the ones worth surfacing as alerts; `ended` and `active` are
// included so the caller can report full counts without a second pass.
function partitionRenewals(rows, asOf) {
  const buckets = { notice_missed: [], ending_soon: [], ended: [], active: [] };
  for (const row of rows) {
    const { flag, days_left: daysLeft } = renewalStatus(row, asOf);
    buckets[flag].push({ ...row, flag, days_left: daysLeft });
  }
  for (const flag of RENEWAL_ORDER) buckets[flag].sort(byUrgency);
  return buckets;
}

function requiredText(value, label, max) {
  const text = typeof value === 'string' ? value.trim() : '';
  if (!text) throw new Error(`${label} is required`);
  if (text.length > max) throw new Error(`${label} must be ${max} characters or fewer`);
  return text;
}

function optionalText(value, label, max) {
  if (value === undefined || value === null || value === '') return null;
  const text = typeof value === 'string' ? value.trim() : '';
  if (!text) return null;
  if (text.length > max) throw new Error(`${label} must be ${max} characters or fewer`);
  return text;
}

function optionalValueCap(value) {
  if (value === undefined || value === null || value === '') return null;
  const amount = Number(value);
  if (!Number.isFinite(amount) || amount <= 0) throw new Error(MAX_VALUE_CAP_DIGITS);
  return amount;
}

function noticeDays(value) {
  if (value === undefined || value === null || value === '') return DEFAULT_NOTICE_DAYS;
  const days = Number(value);
  if (!Number.isInteger(days) || days < 0 || days > MAX_NOTICE_DAYS) {
    throw new Error(`notice_days must be a whole number from 0 to ${MAX_NOTICE_DAYS}`);
  }
  return days;
}

// Validates and normalises a create/update payload against the procure.purchase_contracts constraints
// (title 1-200 chars, reference <=100, terms <=4000, notice_days 0-365, end_date >= start_date).
function validatePurchaseContract(body) {
  const title = requiredText(body.title, 'title', 200);
  const startDay = parseDay(body.start_date, 'start_date');
  const endDay = parseDay(body.end_date, 'end_date');
  if (endDay < startDay) throw new Error('end_date must be on or after start_date');
  return {
    title,
    reference: optionalText(body.reference, 'reference', 100),
    start_date: body.start_date,
    end_date: body.end_date,
    value_cap: optionalValueCap(body.value_cap),
    notice_days: noticeDays(body.notice_days),
    auto_renews: Boolean(body.auto_renews),
    terms: optionalText(body.terms, 'terms', 4000),
  };
}

module.exports = {
  DEFAULT_NOTICE_DAYS,
  MAX_NOTICE_DAYS,
  parseAsOf,
  renewalStatus,
  partitionRenewals,
  validatePurchaseContract,
};
