// Vendor compliance automation (pure functions, no database).
// grc.vendor_compliance_status / grc.vendor_compliance_flags (see
// supabase/migrations/6371_vendor_compliance_requirements.sql) do the per-tenant, per-vendor
// query and the DB-side classification; this module re-implements that same expiry-flagging rule
// as a pure function (so it has unit tests independent of a live database), validates the one
// write input (a compliance requirement), and reshapes rows for the frontend.

const KINDS = ['soc2_type1', 'soc2_type2', 'iso27001', 'dpa', 'pen_test', 'insurance', 'w9', 'nda', 'code_of_conduct'];
const MIN_TIERS = ['low', 'medium', 'high'];
const STATUSES = ['missing', 'expired', 'expiring', 'valid'];
const EXPIRING_WITHIN_DAYS = 30;

const KIND_LABELS = {
  soc2_type1: 'SOC 2 Type I report',
  soc2_type2: 'SOC 2 Type II report',
  iso27001: 'ISO 27001 certificate',
  dpa: 'Data processing agreement',
  pen_test: 'Penetration test',
  insurance: 'Insurance certificate',
  w9: 'W-9 / tax form',
  nda: 'Signed NDA',
  code_of_conduct: 'Code of conduct acknowledgement',
};

const STATUS_LABELS = {
  missing: 'Missing',
  expired: 'Expired',
  expiring: 'Expiring soon',
  valid: 'Valid',
};

// The same classification grc.vendor_compliance_status computes in SQL, as a pure function:
// no evidence at all -> missing; an expiry date already in the past -> expired; an expiry date
// within EXPIRING_WITHIN_DAYS -> expiring; anything else (including no expiry date, e.g. an NDA
// that doesn't expire) -> valid. `today` defaults to now but is injectable for deterministic tests.
const classifyStatus = (evidence, today = new Date()) => {
  if (!evidence || !evidence.evidenceId) return 'missing';
  if (!evidence.expiresOn) return 'valid';
  const expires = evidence.expiresOn instanceof Date ? evidence.expiresOn : new Date(evidence.expiresOn);
  if (Number.isNaN(expires.getTime())) return 'valid';
  const start = new Date(Date.UTC(today.getUTCFullYear(), today.getUTCMonth(), today.getUTCDate()));
  const expiryDay = new Date(Date.UTC(expires.getUTCFullYear(), expires.getUTCMonth(), expires.getUTCDate()));
  const daysUntil = Math.round((expiryDay - start) / 86400000);
  if (daysUntil < 0) return 'expired';
  if (daysUntil <= EXPIRING_WITHIN_DAYS) return 'expiring';
  return 'valid';
};

// Validates a grc.save_vendor_compliance_doc kind value used as a requirement's kind; throws a
// user-facing 400 error, matching the route's error-handling convention.
const parseRequirementInput = (data) => {
  const body = data && typeof data === 'object' ? data : {};
  const kind = body.kind;
  if (!KINDS.includes(kind)) {
    throw Object.assign(new Error(`kind must be one of: ${KINDS.join(', ')}`), { status: 400 });
  }
  const minTier = body.minTier ?? body.min_tier ?? 'low';
  if (!MIN_TIERS.includes(minTier)) {
    throw Object.assign(new Error(`minTier must be one of: ${MIN_TIERS.join(', ')}`), { status: 400 });
  }
  const title = (body.title ?? KIND_LABELS[kind] ?? '').toString().trim();
  if (title.length < 1 || title.length > 200) {
    throw Object.assign(new Error('title must be 1 to 200 characters'), { status: 400 });
  }
  const active = body.active === undefined ? true : Boolean(body.active);
  return { kind, min_tier: minTier, title, active };
};

// One row from grc.vendor_compliance_status, reshaped for the frontend.
const shapeChecklistRow = (row) => ({
  kind: row.kind,
  kindLabel: KIND_LABELS[row.kind] || row.kind,
  title: row.title,
  minTier: row.min_tier,
  evidenceId: row.evidence_id,
  issuedOn: row.issued_on,
  expiresOn: row.expires_on,
  status: STATUSES.includes(row.status) ? row.status : 'missing',
  statusLabel: STATUS_LABELS[row.status] || STATUS_LABELS.missing,
});

// A vendor's checklist (rows from grc.vendor_compliance_status) turned into a summary: the rows
// themselves (worst status first, already ordered by the query, but re-shaped), plus counts and
// one overall flag for the vendor.
const summarizeChecklist = (rawRows) => {
  const rows = (Array.isArray(rawRows) ? rawRows : []).map(shapeChecklistRow);
  const counts = Object.fromEntries(STATUSES.map((status) => [status, 0]));
  rows.forEach((row) => { counts[row.status] += 1; });
  const compliant = counts.missing === 0 && counts.expired === 0 && counts.expiring === 0;
  return { checked: rows.length, counts, compliant, rows };
};

// One row from grc.vendor_compliance_flags, reshaped for the frontend.
const shapeFlagRow = (row) => ({
  profileId: row.profile_id,
  vendorName: row.vendor_name,
  tier: row.tier,
  missingCount: row.missing_count ?? 0,
  expiredCount: row.expired_count ?? 0,
  expiringCount: row.expiring_count ?? 0,
  worstStatus: STATUSES.includes(row.worst_status) ? row.worst_status : 'valid',
});

// The fleet-wide dashboard: flagged vendors plus a headline count.
const summarizeFlags = (rawRows) => {
  const rows = (Array.isArray(rawRows) ? rawRows : []).map(shapeFlagRow);
  return {
    flaggedVendors: rows.length,
    needsAttention: rows.filter((r) => r.worstStatus === 'missing' || r.worstStatus === 'expired').length,
    rows,
  };
};

module.exports = {
  KINDS,
  MIN_TIERS,
  STATUSES,
  KIND_LABELS,
  STATUS_LABELS,
  EXPIRING_WITHIN_DAYS,
  classifyStatus,
  parseRequirementInput,
  shapeChecklistRow,
  summarizeChecklist,
  shapeFlagRow,
  summarizeFlags,
};
