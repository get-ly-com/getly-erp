// Collaborative S&OP maths. Pure functions, no database.
// A cycle is one period (calendar month). Demand planning, supply/operations and finance each
// propose a number for that period, with a note explaining it; this module turns those proposals
// into one summary a human uses to reach a consensus plan. It never picks the consensus itself.

const ROLES = ['demand_planner', 'supply_planner', 'finance'];
const MAX_NOTE = 1000;
const PERIOD = /^\d{4}-(0[1-9]|1[0-2])$/;

const round2 = (value) => Math.round(value * 100) / 100;
const mean = (values) => (values.length ? values.reduce((total, value) => total + value, 0) / values.length : null);

// "YYYY-MM" to the first day of that month, as the database stores it.
const parsePeriodMonth = (value) => {
  if (typeof value !== 'string' || !PERIOD.test(value)) throw new TypeError('Period must be a month, YYYY-MM');
  return `${value}-01`;
};

const validateRole = (role) => {
  if (!ROLES.includes(role)) throw new TypeError(`Role must be one of ${ROLES.join(', ')}`);
  return role;
};

const validateQty = (value, label = 'Proposed quantity') => {
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed < 0) throw new TypeError(`${label} must be zero or more`);
  return round2(parsed);
};

const validateNote = (value) => {
  if (value === null || value === undefined || value === '') return null;
  const text = String(value).trim();
  if (text.length > MAX_NOTE) throw new TypeError(`Keep the note under ${MAX_NOTE} characters`);
  return text || null;
};

// proposals: rows sorted oldest first; only the latest one per role counts as that role's current position.
const latestByRole = (proposals) => {
  const latest = {};
  for (const row of proposals) {
    if (!ROLES.includes(row.role)) continue;
    latest[row.role] = row;
  }
  return latest;
};

// How far a role's proposal sits from the statistical baseline, as a percentage. Null with no baseline.
const varianceVsBaseline = (qty, baselineQty) => {
  if (baselineQty === null || baselineQty === undefined || !Number.isFinite(Number(baselineQty)) || Number(baselineQty) === 0) return null;
  return round2(((qty - Number(baselineQty)) / Number(baselineQty)) * 100);
};

// Summarizes a cycle's proposals: each role's current position, whether all three have weighed in,
// a plain average as a starting suggestion, how far apart they are, and variance against the baseline.
const summarizeCycle = ({ proposals = [], baselineQty = null } = {}) => {
  const latest = latestByRole(proposals);
  const ready = ROLES.every((role) => latest[role] !== undefined);
  const values = ROLES.map((role) => latest[role]?.proposed_qty).filter((value) => value !== undefined);
  const average = values.length ? round2(mean(values)) : null;
  const spread = values.length ? round2(Math.max(...values) - Math.min(...values)) : null;

  return {
    roles: ROLES,
    latest_by_role: Object.fromEntries(ROLES.map((role) => [role, latest[role]
      ? {
        proposed_qty: latest[role].proposed_qty,
        note: latest[role].note ?? null,
        created_at: latest[role].created_at,
        variance_vs_baseline_pct: varianceVsBaseline(latest[role].proposed_qty, baselineQty)
      }
      : null])),
    ready_for_consensus: ready,
    suggested_average: average,
    spread,
    baseline_qty: baselineQty === null || baselineQty === undefined ? null : round2(Number(baselineQty))
  };
};

module.exports = {
  ROLES,
  MAX_NOTE,
  parsePeriodMonth,
  validateRole,
  validateQty,
  validateNote,
  latestByRole,
  varianceVsBaseline,
  summarizeCycle
};
