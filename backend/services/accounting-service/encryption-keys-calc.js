// Encryption key rotation automation (gap register category 57 "Data Encryption", item "Encryption
// key rotation automation"). Pure functions, no database. The route file (./encryption-keys.js)
// calls security.enc_key_overdue(p_tenant) (migration 6401) and ranks the result here, the same
// split sox-control-calc.js's rankOverdue uses for compliance.sox_control_overdue.

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

const isIsoDate = (value) => ISO_DATE.test(value || '') && !Number.isNaN(Date.parse(`${value}T00:00:00Z`));

// Takes the raw rows security.enc_key_overdue(p_tenant) returns (one per key past its own
// rotation_days cadence, with next_due already computed in SQL) and ranks them most-overdue-first,
// ties broken by key name. A malformed next_due is dropped rather than thrown, since this runs on
// whatever the database currently holds.
const rankOverdueKeys = (rows = [], asOf) => {
  if (!isIsoDate(asOf)) throw new Error('asOf must be YYYY-MM-DD');
  return rows
    .filter((row) => isIsoDate(row?.next_due))
    .map((row) => ({
      ...row,
      days_overdue: Math.round((Date.parse(`${asOf}T00:00:00Z`) - Date.parse(`${row.next_due}T00:00:00Z`)) / 86400000),
    }))
    .sort((a, b) => b.days_overdue - a.days_overdue || String(a.name).localeCompare(String(b.name)));
};

module.exports = { rankOverdueKeys };
