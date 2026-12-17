// Access certification automation: pure functions (no database). The SQL side
// (compliance.access_cert_next_due / access_certification_overdue, migration 6400) computes the
// same next-due date in Postgres for the overdue query and the nightly cron sweep; this file mirrors
// that day-count arithmetic in JS for the route layer and ranks the overdue list the same way
// sox-control-calc.js's rankOverdue does for SOX controls.
//
// Roles are the four that are live on public.tenant_members today -- owner, admin, accountant,
// viewer. No other role (manager, auditor, hr, stock, sales, ...) is ever valid here.

const ROLES = Object.freeze(['owner', 'admin', 'accountant', 'viewer']);

// One quarter, in days. Matches compliance.sox_cycle_days('quarterly') exactly, so both features
// share one definition of "a quarter" instead of drifting apart.
const CERT_CYCLE_DAYS = 91;

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

const isIsoDate = (value) => ISO_DATE.test(value || '') && !Number.isNaN(Date.parse(`${value}T00:00:00Z`));

const requireIsoDate = (value, label) => {
  if (!isIsoDate(value)) throw new Error(`${label} must be YYYY-MM-DD`);
  return value;
};

// Next certification due date: one cycle after `since` (the last certification, or the member's
// join date when never certified).
const nextDue = (since) => {
  requireIsoDate(since, 'since');
  const ms = Date.parse(`${since}T00:00:00Z`) + CERT_CYCLE_DAYS * 86400000;
  return new Date(ms).toISOString().slice(0, 10);
};

// Takes the rows compliance.access_certification_overdue(p_tenant) returns (one per tenant member
// overdue for certification, with next_due already computed in SQL) and ranks them for the
// "certification overdue" screen/notification: most overdue first, ties broken by user_id. A
// malformed or missing next_due is dropped rather than thrown, since this runs on whatever the
// database currently holds.
const rankOverdue = (rows = [], asOf) => {
  requireIsoDate(asOf, 'asOf');
  return rows
    .filter((row) => isIsoDate(row?.next_due))
    .map((row) => ({
      ...row,
      days_overdue: Math.round((Date.parse(`${asOf}T00:00:00Z`) - Date.parse(`${row.next_due}T00:00:00Z`)) / 86400000),
    }))
    .sort((a, b) => b.days_overdue - a.days_overdue || String(a.user_id).localeCompare(String(b.user_id)));
};

const validateRole = (role) => ROLES.includes(role);

module.exports = {
  ROLES,
  CERT_CYCLE_DAYS,
  isIsoDate,
  requireIsoDate,
  nextDue,
  rankOverdue,
  validateRole,
};
