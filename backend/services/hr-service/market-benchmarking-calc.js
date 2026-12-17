// Pure helpers for the salary benchmarking integration framework: validating market-data-source
// registrations, and the comparison math that flags a comp grade's pay band against stored market
// percentiles. No database or network calls here, so these are fully unit-testable. This module
// never talks to a market-data provider's API - see market-benchmarking.js and migration 6364 for
// why (that needs a paid data license this project does not have and must not fabricate).

const MAX_PROVIDER_NAME = 120;
const MAX_NOTES = 2000;

const MAPPING_METHODS = ['manual', 'title_match', 'custom_mapping'];
const SYNC_STATUSES = ['never_synced', 'pending', 'success', 'failed'];

const DEFAULT_THRESHOLD_PCT = 10;
const MIN_THRESHOLD_PCT = 1;
const MAX_THRESHOLD_PCT = 100;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

function normalizeProviderName(value) {
  const name = String(value || '').trim();
  if (!name || name.length > MAX_PROVIDER_NAME) throw badRequest(`provider_name is required, up to ${MAX_PROVIDER_NAME} characters`);
  return name;
}

function normalizeMappingMethod(value) {
  const method = value === undefined || value === null || value === '' ? 'manual' : value;
  if (!MAPPING_METHODS.includes(method)) throw badRequest(`mapping_method must be one of: ${MAPPING_METHODS.join(', ')}`);
  return method;
}

function normalizeNotes(value) {
  if (value === undefined || value === null || value === '') return null;
  const notes = String(value).trim();
  if (notes.length > MAX_NOTES) throw badRequest(`notes is limited to ${MAX_NOTES} characters`);
  return notes;
}

// Fields accepted when registering (or editing) a market-data source. Never a credential value.
function normalizeSourceInput(body) {
  return {
    provider_name: normalizeProviderName(body?.provider_name),
    mapping_method: normalizeMappingMethod(body?.mapping_method),
    credentials_configured: Boolean(body?.credentials_configured),
    enabled: Boolean(body?.enabled),
    notes: normalizeNotes(body?.notes),
  };
}

function normalizeSyncStatus(value) {
  if (!SYNC_STATUSES.includes(value)) throw badRequest(`last_sync_status must be one of: ${SYNC_STATUSES.join(', ')}`);
  return value;
}

// Accepts a threshold expressed as a percent (e.g. 10 for +-10%); defaults to 10 when not given.
function normalizeThresholdPct(value) {
  if (value === undefined || value === null || value === '') return DEFAULT_THRESHOLD_PCT;
  const pct = Number(value);
  if (!Number.isFinite(pct) || pct < MIN_THRESHOLD_PCT || pct > MAX_THRESHOLD_PCT) {
    throw badRequest(`threshold_pct must be a number between ${MIN_THRESHOLD_PCT} and ${MAX_THRESHOLD_PCT}`);
  }
  return pct;
}

const norm = (value) => String(value ?? '').trim().toLowerCase();
const average = (values) => (values.length ? values.reduce((sum, v) => sum + v, 0) / values.length : null);
const round2 = (value) => (value === null || value === undefined ? null : Math.round(value * 100) / 100);

// A benchmark matches a band when: currencies agree, the benchmark's level (when it has one) is the
// band's grade code or grade name, and (when a location filter is given) the benchmark's location
// matches it exactly. A benchmark with no level matches every grade in that currency (role-only data);
// mirrors the matching comp.market_view already does for bands vs. benchmarks.
function benchmarksForBand(band, benchmarks, location) {
  const wantLocation = location ? norm(location) : null;
  return benchmarks.filter((b) => {
    if (norm(b.currency) !== norm(band.currency)) return false;
    if (wantLocation !== null && norm(b.location) !== wantLocation) return false;
    if (!b.level) return true;
    return norm(b.level) === norm(band.code) || norm(b.level) === norm(band.name);
  });
}

// Compares every comp grade band against stored market benchmarks and flags bands that sit
// significantly below or above market, using a configurable +-threshold around the band's midpoint
// vs. the market p50. Pure function: no I/O, so every path (missing band data, missing market data,
// multiple matching rows, boundary thresholds) is covered by a plain unit test.
function compareBandsToMarket(bands, benchmarks, { thresholdPct = DEFAULT_THRESHOLD_PCT, location = null } = {}) {
  const pct = normalizeThresholdPct(thresholdPct);
  const lowerBound = 1 - pct / 100;
  const upperBound = 1 + pct / 100;

  const rows = (bands || []).map((band) => {
    const matches = benchmarksForBand(band, benchmarks || [], location);
    const marketP25 = round2(average(matches.map((m) => Number(m.p25)).filter(Number.isFinite)));
    const marketP50 = round2(average(matches.map((m) => Number(m.p50)).filter(Number.isFinite)));
    const marketP75 = round2(average(matches.map((m) => Number(m.p75)).filter(Number.isFinite)));
    const marketP90 = round2(average(matches.map((m) => Number(m.p90)).filter(Number.isFinite)));

    const mid = Number.isFinite(Number(band.mid)) && Number(band.mid) > 0 ? Number(band.mid) : null;
    const hasMarket = matches.length > 0 && marketP50 !== null && marketP50 > 0;

    let ratio = null;
    let flag = 'missing_data';
    if (mid !== null && hasMarket) {
      ratio = round2(mid / marketP50);
      if (ratio <= lowerBound) flag = 'below_market';
      else if (ratio >= upperBound) flag = 'above_market';
      else flag = 'in_range';
    }

    return {
      grade_id: band.grade_id,
      code: band.code,
      name: band.name ?? null,
      currency: band.currency,
      mid: band.mid ?? null,
      min: band.min ?? null,
      max: band.max ?? null,
      market_p25: marketP25,
      market_p50: marketP50,
      market_p75: marketP75,
      market_p90: marketP90,
      matches: matches.length,
      mid_vs_market: ratio,
      flag,
    };
  });

  const summary = rows.reduce((acc, row) => {
    acc.total += 1;
    acc[row.flag] = (acc[row.flag] || 0) + 1;
    return acc;
  }, { total: 0, below_market: 0, above_market: 0, in_range: 0, missing_data: 0 });

  return { threshold_pct: pct, location: location || null, bands: rows, summary };
}

module.exports = {
  normalizeProviderName,
  normalizeMappingMethod,
  normalizeNotes,
  normalizeSourceInput,
  normalizeSyncStatus,
  normalizeThresholdPct,
  compareBandsToMarket,
  MAPPING_METHODS,
  SYNC_STATUSES,
  DEFAULT_THRESHOLD_PCT,
};
