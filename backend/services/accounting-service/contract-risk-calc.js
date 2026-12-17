// Contract risk scoring: pure, deterministic rules over whatever signals a contract already has.
// No AI/ML -- a fixed set of weighted checks, each independently explainable. No database access.
//
// Inputs are the plain facts the route layer already reads from revenue.contracts,
// revenue.contract_obligations and the clause library (accounting.contract_clause_links / revenue.clauses):
//   contract: { value, currency, auto_renew, notice_days, end_date, start_date, status }
//   asOf: 'YYYY-MM-DD' (defaults to today when omitted by the caller)
//   clauseTexts: string[] -- title + category of every clause currently linked to the contract
//   overdueObligationCount: number -- open obligations whose due_date is before asOf
//   historicalValues: number[] -- the *other* contracts' values for the same counterparty (same
//     customer_id or vendor_id), excluding this contract and any null/zero values
//
// Output: { score, level, factors: [{ key, label, points, detail }] }, score capped at 0-100.

const DAY_MS = 86400000;
const DATE_PATTERN = /^\d{4}-\d{2}-\d{2}$/;

const MAX_SCORE = 100;
const SHORT_NOTICE_DAYS = 15;
const OVERDUE_POINTS_PER_ITEM = 8;
const OVERDUE_POINTS_CAP = 30;
const VALUE_OUTLIER_HIGH_MULTIPLE = 2;
const VALUE_OUTLIER_LOW_MULTIPLE = 0.5;
const MIN_HISTORY_FOR_OUTLIER = 2;

// Standard clause types a well-formed contract is expected to carry. Matched by a case-insensitive
// substring over each linked clause's title and category text -- the clause library's own categories
// are free text per tenant (see revenue.clauses), so this looks at wording, not a fixed category enum.
const STANDARD_CLAUSE_TYPES = [
  { key: 'liability', label: 'Limitation of liability', pattern: /liabilit/i, points: 12 },
  { key: 'indemnification', label: 'Indemnification', pattern: /indemnif/i, points: 12 },
  { key: 'termination', label: 'Termination', pattern: /terminat/i, points: 10 },
  { key: 'confidentiality', label: 'Confidentiality', pattern: /confidential|non-disclosure|nda/i, points: 6 },
];

function parseDay(value) {
  if (typeof value !== 'string' || !DATE_PATTERN.test(value)) return null;
  const [year, month, day] = value.split('-').map(Number);
  const ms = Date.UTC(year, month - 1, day);
  const date = new Date(ms);
  if (date.getUTCFullYear() !== year || date.getUTCMonth() !== month - 1 || date.getUTCDate() !== day) return null;
  return ms / DAY_MS;
}

function todayIso() {
  return new Date().toISOString().slice(0, 10);
}

// Factor 1: which of the standard clause types are missing from what's actually attached.
function missingClauseFactors(clauseTexts) {
  const haystack = (Array.isArray(clauseTexts) ? clauseTexts : []).filter((t) => typeof t === 'string').join(' | ');
  return STANDARD_CLAUSE_TYPES
    .filter((type) => !type.pattern.test(haystack))
    .map((type) => ({
      key: `missing_clause:${type.key}`,
      label: `Missing standard clause: ${type.label}`,
      points: type.points,
      detail: `No linked clause mentions ${type.label.toLowerCase()}.`,
    }));
}

// Factor 2: renewal and notice-window risk, mirroring the three cases migration 6372 alerts on for
// procurement contracts (short notice, inside the window now, quietly auto-renewed past it).
function renewalFactors(contract, asOfDay) {
  const factors = [];
  const noticeDays = Number.isInteger(contract.notice_days) ? contract.notice_days : null;
  const endDay = parseDay(contract.end_date);
  const isActive = contract.status === 'active' || contract.status === 'approved' || contract.status === 'out_for_signature';

  if (contract.auto_renew && noticeDays !== null && noticeDays < SHORT_NOTICE_DAYS) {
    factors.push({
      key: 'short_notice_window',
      label: 'Short notice window on an auto-renewing contract',
      points: 15,
      detail: `Only ${noticeDays} day(s) notice to stop it renewing itself.`,
    });
  }

  if (isActive && endDay !== null && noticeDays !== null) {
    const daysUntilEnd = endDay - asOfDay;
    if (daysUntilEnd >= 0 && daysUntilEnd <= noticeDays) {
      factors.push({
        key: 'inside_notice_window',
        label: 'Inside its own notice window',
        points: 10,
        detail: `Ends in ${daysUntilEnd} day(s); the ${noticeDays}-day notice window to act is closing.`,
      });
    }
    if (contract.auto_renew && daysUntilEnd < 0) {
      factors.push({
        key: 'quietly_auto_renewed',
        label: 'Auto-renewed past its notice window',
        points: 20,
        detail: 'Its end date has passed while still active and auto-renewing -- it renewed itself before anyone could give notice.',
      });
    }
  }

  return factors;
}

// Factor 3: obligations already overdue on this contract (a breach risk, by either party).
function overdueObligationFactor(overdueObligationCount) {
  const count = Number.isInteger(overdueObligationCount) ? overdueObligationCount : 0;
  if (count <= 0) return null;
  const points = Math.min(count * OVERDUE_POINTS_PER_ITEM, OVERDUE_POINTS_CAP);
  return {
    key: 'overdue_obligations',
    label: 'Overdue obligations',
    points,
    detail: `${count} obligation(s) past their due date and still open.`,
  };
}

// Factor 4: the contract's value is far outside the counterparty's own historical norm.
function valueOutlierFactor(value, historicalValues) {
  const history = (Array.isArray(historicalValues) ? historicalValues : [])
    .filter((v) => typeof v === 'number' && Number.isFinite(v) && v > 0);
  if (typeof value !== 'number' || !Number.isFinite(value) || value <= 0) return null;
  if (history.length < MIN_HISTORY_FOR_OUTLIER) return null;

  const mean = history.reduce((sum, v) => sum + v, 0) / history.length;
  if (mean <= 0) return null;
  const ratio = value / mean;
  if (ratio >= VALUE_OUTLIER_HIGH_MULTIPLE) {
    return {
      key: 'value_outlier_high',
      label: 'Value far above the counterparty\'s historical norm',
      points: 15,
      detail: `Value is ${ratio.toFixed(1)}x the counterparty's average of ${mean.toFixed(2)} across ${history.length} other contract(s).`,
    };
  }
  if (ratio <= VALUE_OUTLIER_LOW_MULTIPLE) {
    return {
      key: 'value_outlier_low',
      label: 'Value far below the counterparty\'s historical norm',
      points: 15,
      detail: `Value is ${ratio.toFixed(1)}x the counterparty's average of ${mean.toFixed(2)} across ${history.length} other contract(s).`,
    };
  }
  return null;
}

function levelForScore(score) {
  if (score >= 70) return 'critical';
  if (score >= 45) return 'high';
  if (score >= 20) return 'medium';
  return 'low';
}

// Combine every factor into one capped score and a level. asOf defaults to today for callers that
// do not already have a validated as-of date (the route layer validates and passes one explicitly).
function computeContractRisk({ contract, asOf, clauseTexts, overdueObligationCount, historicalValues }) {
  if (!contract || typeof contract !== 'object') throw new Error('contract is required');
  const asOfDay = parseDay(asOf) ?? parseDay(todayIso());

  const factors = [
    ...missingClauseFactors(clauseTexts),
    ...renewalFactors(contract, asOfDay),
    overdueObligationFactor(overdueObligationCount),
    valueOutlierFactor(contract.value, historicalValues),
  ].filter(Boolean);

  const rawScore = factors.reduce((sum, f) => sum + f.points, 0);
  const score = Math.max(0, Math.min(MAX_SCORE, rawScore));

  return { score, level: levelForScore(score), factors };
}

module.exports = {
  STANDARD_CLAUSE_TYPES,
  computeContractRisk,
};
