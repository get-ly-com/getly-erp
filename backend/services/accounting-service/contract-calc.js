// Pure contract logic: date-derived status, obligation windows and clause resolution.
// No database access. Dates are calendar days in YYYY-MM-DD form and are compared as whole days.

const DAY_MS = 86400000;
const DATE_PATTERN = /^\d{4}-\d{2}-\d{2}$/;
const DEFAULT_ALERT_DAYS = 30;
const DEFAULT_WINDOW_DAYS = 30;
const DONE_STATUS = 'done';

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

function optionalDay(value, label) {
  if (value === null || value === undefined || value === '') return null;
  return parseDay(value, label);
}

function requiredText(value, label) {
  const text = typeof value === 'string' ? value.trim() : '';
  if (!text) throw new Error(`${label} is required`);
  return text;
}

function normaliseValue(value) {
  if (value === null || value === undefined || value === '') return null;
  const amount = Number(value);
  if (!Number.isFinite(amount) || amount < 0) {
    throw new Error('value must be a non-negative number');
  }
  return amount;
}

function normaliseCurrency(value) {
  const code = typeof value === 'string' ? value.trim().toUpperCase() : '';
  return code || null;
}

// Status is derived from the dates. A stored terminated flag is the only override.
function deriveContractStatus(contract, asOf, options = {}) {
  const alertDays = options.alertDays ?? DEFAULT_ALERT_DAYS;
  const asOfDay = parseDay(asOf, 'as-of date');
  if (contract.terminated) return 'terminated';
  const startDay = optionalDay(contract.start_date, 'start_date');
  const endDay = optionalDay(contract.end_date, 'end_date');
  if (startDay !== null && startDay > asOfDay) return 'upcoming';
  if (endDay === null) return 'active';
  if (endDay < asOfDay) return 'expired';
  if (endDay - asOfDay <= alertDays) return 'expiring';
  return 'active';
}

function validateContract(input) {
  const startDay = optionalDay(input.start_date, 'start_date');
  const endDay = optionalDay(input.end_date, 'end_date');
  if (startDay !== null && endDay !== null && endDay < startDay) {
    throw new Error('end_date must be on or after start_date');
  }
  return {
    party: requiredText(input.party, 'party'),
    title: requiredText(input.title, 'title'),
    start_date: input.start_date || null,
    end_date: input.end_date || null,
    value: normaliseValue(input.value),
    currency: normaliseCurrency(input.currency),
    terminated: Boolean(input.terminated),
  };
}

function classifyObligation(obligation, asOfDay, windowDays, buckets) {
  if (obligation.status === DONE_STATUS) return;
  const dueDay = optionalDay(obligation.due_date, 'due_date');
  if (dueDay === null) return;
  const daysUntil = dueDay - asOfDay;
  const item = { ...obligation, days_until: daysUntil };
  if (daysUntil < 0) {
    buckets.overdue.push(item);
  } else if (daysUntil <= windowDays) {
    buckets.due_within_window.push(item);
  }
}

function byDaysUntil(a, b) {
  return a.days_until - b.days_until;
}

// Overdue items (most overdue first) and open items due within the window (soonest first).
function obligationWindow(obligations, asOf, windowDays = DEFAULT_WINDOW_DAYS) {
  if (!Number.isInteger(windowDays) || windowDays < 0) {
    throw new Error('windowDays must be a non-negative integer');
  }
  const asOfDay = parseDay(asOf, 'as-of date');
  const buckets = { overdue: [], due_within_window: [] };
  for (const obligation of obligations) {
    classifyObligation(obligation, asOfDay, windowDays, buckets);
  }
  return {
    overdue: buckets.overdue.sort(byDaysUntil),
    due_within_window: buckets.due_within_window.sort(byDaysUntil),
  };
}

function validateClause(input) {
  return {
    name: requiredText(input.name, 'name'),
    category: requiredText(input.category, 'category'),
    body: typeof input.body === 'string' ? input.body : '',
  };
}

// Clauses a contract references, in the contract's order. Ids not found in the library are reported.
function resolveContractClauses(contract, library) {
  const ids = Array.isArray(contract.clause_ids) ? contract.clause_ids : [];
  const byId = new Map(library.map((clause) => [clause.id, clause]));
  return {
    clauses: ids.filter((id) => byId.has(id)).map((id) => byId.get(id)),
    missing_ids: ids.filter((id) => !byId.has(id)),
  };
}

const MAX_WINDOW_DAYS = 365;
const DATE_STATUSES = ['upcoming', 'active', 'expiring', 'expired', 'terminated'];

// Query-string window for the obligations list. Empty means the default.
function parseWindowDays(value) {
  if (value === undefined || value === null || value === '') return DEFAULT_WINDOW_DAYS;
  const days = Number(value);
  if (!Number.isInteger(days) || days < 0 || days > MAX_WINDOW_DAYS) {
    throw new Error(`window_days must be a whole number from 0 to ${MAX_WINDOW_DAYS}`);
  }
  return days;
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

// Copies of the rows with date_status added. A workflow status of 'terminated' counts as terminated.
// Each row's own alert_days decides when it starts counting as expiring.
function withDateStatus(rows, asOf, onlyStatus) {
  if (onlyStatus && !DATE_STATUSES.includes(onlyStatus)) {
    throw new Error(`status must be one of ${DATE_STATUSES.join(', ')}`);
  }
  const mapped = rows.map((row) => ({
    ...row,
    date_status: deriveContractStatus(
      { ...row, terminated: row.status === 'terminated' },
      asOf,
      { alertDays: Number.isInteger(row.alert_days) ? row.alert_days : DEFAULT_ALERT_DAYS },
    ),
  }));
  return onlyStatus ? mapped.filter((row) => row.date_status === onlyStatus) : mapped;
}

function nextClausePosition(links) {
  return links.reduce((max, link) => Math.max(max, Number(link.position) || 0), 0) + 1;
}

// Actions for revenue.set_contract_status: move back to draft, link an e-sign request,
// mark signed outside the e-sign flow, end the contract, or extend it on renewal.
const STATUS_ACTIONS = ['draft', 'link_signature', 'signed', 'terminate', 'renew'];

// Validates an optional YYYY-MM-DD date, returning it unchanged (or undefined if absent).
function validateOptionalDate(value, label) {
  if (value === undefined || value === null || value === '') return undefined;
  parseDay(value, label);
  return value;
}

// Shapes and checks the body for POST /contracts/:id/status before it reaches the database.
function validateStatusAction(action, data = {}) {
  if (!STATUS_ACTIONS.includes(action)) {
    throw new Error(`action must be one of ${STATUS_ACTIONS.join(', ')}`);
  }
  const takesDate = action === 'signed' || action === 'terminate';
  const takesNote = action === 'draft' || action === 'terminate';
  return {
    action,
    date: takesDate ? validateOptionalDate(data.date, 'date') : undefined,
    note: takesNote && typeof data.note === 'string' ? (data.note.trim() || undefined) : undefined,
  };
}

// A rejection must say what needs to change; an approval note is optional. Mirrors the
// database's own check so the caller gets a 400 instead of an opaque database error.
function validateDecideNote(approve, note) {
  const trimmed = typeof note === 'string' ? note.trim() : '';
  if (!approve && !trimmed) {
    throw new Error('Say what needs to change');
  }
  return trimmed || undefined;
}

module.exports = {
  DATE_STATUSES,
  STATUS_ACTIONS,
  parseWindowDays,
  parseAsOf,
  withDateStatus,
  nextClausePosition,
  deriveContractStatus,
  validateContract,
  obligationWindow,
  resolveContractClauses,
  validateClause,
  validateOptionalDate,
  validateStatusAction,
  validateDecideNote,
};
