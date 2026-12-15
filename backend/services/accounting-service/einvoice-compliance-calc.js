// E-invoicing compliance dashboard (pure functions, no database).
// The database function einvoice.compliance_dashboard already classifies each row as
// failed / overdue / stuck / ok (see supabase/migrations/6350_einvoice_compliance_dashboard.sql);
// this module turns that row list into the counts and headline the route and UI need, and
// validates the one input (how many hours before an unresolved document counts as "stuck").

const SEVERITIES = ['failed', 'overdue', 'stuck', 'ok'];
const MIN_STUCK_HOURS = 1;
const MAX_STUCK_HOURS = 720; // 30 days
const DEFAULT_STUCK_HOURS = 24;

const SEVERITY_LABELS = {
  failed: 'Failed',
  overdue: 'Overdue for retry',
  stuck: 'Stuck, not yet overdue',
  ok: 'Waiting normally',
};

// Returns a whole number of hours from 1 to 720, or throws with a user-facing message.
const parseStuckAfterHours = (value) => {
  if (value === undefined || value === null || value === '') return DEFAULT_STUCK_HOURS;
  const hours = Number(value);
  if (!Number.isInteger(hours) || hours < MIN_STUCK_HOURS || hours > MAX_STUCK_HOURS) {
    throw Object.assign(new Error(`stuck_after_hours must be a whole number from ${MIN_STUCK_HOURS} to ${MAX_STUCK_HOURS}`), { status: 400 });
  }
  return hours;
};

// One row from einvoice.compliance_dashboard, reshaped for the frontend (camelCase, no nulls lost).
const shapeRow = (row) => ({
  scheme: row.scheme,
  documentNumber: row.document_number,
  status: row.status,
  attempts: row.attempts ?? 0,
  nextAttemptAt: row.next_attempt_at,
  createdAt: row.created_at,
  hoursWaiting: row.hours_waiting === null || row.hours_waiting === undefined ? null : Number(row.hours_waiting),
  severity: SEVERITIES.includes(row.severity) ? row.severity : 'ok',
  severityLabel: SEVERITY_LABELS[row.severity] || SEVERITY_LABELS.ok,
});

// Rows grouped by scheme, worst-severity-first within each scheme, plus a counts summary
// across every scheme so the dashboard can show one headline number.
const summarize = (rawRows, stuckAfterHours) => {
  const rows = (Array.isArray(rawRows) ? rawRows : []).map(shapeRow);
  const counts = Object.fromEntries(SEVERITIES.map((severity) => [severity, 0]));
  rows.forEach((row) => { counts[row.severity] += 1; });

  const bySchemeMap = new Map();
  rows.forEach((row) => {
    const group = bySchemeMap.get(row.scheme) || [];
    bySchemeMap.set(row.scheme, [...group, row]);
  });
  const severityRank = Object.fromEntries(SEVERITIES.map((severity, index) => [severity, index]));
  const bySchemes = [...bySchemeMap.entries()]
    .map(([scheme, schemeRows]) => ({
      scheme,
      count: schemeRows.length,
      worstSeverity: schemeRows.reduce((worst, row) => (severityRank[row.severity] < severityRank[worst] ? row.severity : worst), 'ok'),
      rows: schemeRows,
    }))
    .sort((a, b) => severityRank[a.worstSeverity] - severityRank[b.worstSeverity] || b.count - a.count || a.scheme.localeCompare(b.scheme));

  return {
    stuckAfterHours,
    checked: rows.length,
    counts,
    needsAttention: counts.failed + counts.overdue + counts.stuck,
    bySchemes,
  };
};

module.exports = {
  SEVERITIES,
  SEVERITY_LABELS,
  MIN_STUCK_HOURS,
  MAX_STUCK_HOURS,
  DEFAULT_STUCK_HOURS,
  parseStuckAfterHours,
  summarize,
};
