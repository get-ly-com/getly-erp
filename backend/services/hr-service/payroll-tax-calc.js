// Payroll tax compliance: pure helpers for the payroll-tax routes. Pure functions, no I/O, no AI.
//
// The obligations list, the filing frequency and the due-date math all come from the country packs
// via hr.tax_filing_checklist (migration 957's accounting.country_packs, read there) — this module
// does not re-derive any of that. What is here is request validation shared by the routes, and a
// small amount of presentation logic (a status bucket for a filing, given its stored status and due
// date) that the database's computed is_overdue flag does not need to carry.

const TAX_TYPES = ['income', 'social_security', 'unemployment', 'sales', 'custom'];
const MAX_AMOUNT = 1e10;
const MAX_JURISDICTION = 120;
const MAX_PERIOD = 40;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const jurisdiction = (value) => {
  const text = typeof value === 'string' ? value.trim() : '';
  if (!text || text.length > MAX_JURISDICTION) throw badRequest(`Enter the tax authority or region, up to ${MAX_JURISDICTION} characters`);
  return text;
};

const period = (value) => {
  const text = typeof value === 'string' ? value.trim() : '';
  if (!text || text.length > MAX_PERIOD) throw badRequest('Enter the period, like Q4 2026 or Nov 2026');
  return text;
};

const taxType = (value) => {
  if (!TAX_TYPES.includes(value)) throw badRequest(`Pick a tax type: ${TAX_TYPES.join(', ')}`);
  return value;
};

// amount_due / amount_paid: optional on create, required (and not negative) when recording a payment
const amount = (value, label, { required = false } = {}) => {
  if (value === undefined || value === null || value === '') {
    if (required) throw badRequest(`Enter the ${label}`);
    return null;
  }
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed < 0 || parsed >= MAX_AMOUNT) throw badRequest(`Enter a valid ${label}`);
  return parsed;
};

const DATE = /^\d{4}-\d{2}-\d{2}$/;

const date = (value, message) => {
  if (typeof value !== 'string' || !DATE.test(value) || Number.isNaN(Date.parse(value))) throw badRequest(message);
  return value;
};

const optionalText = (value, max) => {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string') throw badRequest('That value must be text');
  const text = value.trim().slice(0, max);
  return text || null;
};

// A https:// link only, same rule the database applies to evidence_url
const evidenceUrl = (value) => {
  const text = optionalText(value, 2000);
  if (text && !/^https:\/\//i.test(text)) throw badRequest('Confirmation link must start with https://');
  return text;
};

// How urgent a filing is, from its stored status and due date — used only to sort/highlight in the
// response; the authoritative overdue flag (is_overdue) is computed by the database.
const URGENCY_DONE = new Set(['accepted', 'paid']);

const urgencyOf = (filing) => {
  if (URGENCY_DONE.has(filing.status)) return 'done';
  if (filing.is_overdue || filing.status === 'overdue') return 'overdue';
  if (typeof filing.days_until_due === 'number' && filing.days_until_due <= 14) return 'due_soon';
  return 'scheduled';
};

// Sorted soonest/most-urgent first; done filings last
const sortFilings = (filings) => {
  const rank = { overdue: 0, due_soon: 1, scheduled: 2, done: 3 };
  return [...filings]
    .map((filing) => ({ ...filing, urgency: urgencyOf(filing) }))
    .sort((a, b) => (rank[a.urgency] - rank[b.urgency]) || String(a.due_date).localeCompare(String(b.due_date)));
};

module.exports = {
  TAX_TYPES,
  badRequest,
  jurisdiction,
  period,
  taxType,
  amount,
  date,
  optionalText,
  evidenceUrl,
  urgencyOf,
  sortFilings
};
