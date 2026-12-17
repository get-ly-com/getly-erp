// Tests for the salary benchmarking integration framework's pure helpers: market-data-source input
// validation, and the band-vs-market comparison math. No database, no network.
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  normalizeProviderName,
  normalizeMappingMethod,
  normalizeNotes,
  normalizeSourceInput,
  normalizeSyncStatus,
  normalizeThresholdPct,
  compareBandsToMarket,
} = require('./market-benchmarking-calc');

// ---------- provider name / mapping method / notes ----------

test('normalizeProviderName trims and caps length', () => {
  assert.equal(normalizeProviderName('  Radford  '), 'Radford');
  assert.throws(() => normalizeProviderName(''), /required/);
  assert.throws(() => normalizeProviderName('x'.repeat(121)), /required/);
});

test('normalizeMappingMethod defaults to manual and rejects unknown values', () => {
  assert.equal(normalizeMappingMethod(undefined), 'manual');
  assert.equal(normalizeMappingMethod(''), 'manual');
  assert.equal(normalizeMappingMethod('title_match'), 'title_match');
  assert.throws(() => normalizeMappingMethod('ai_guess'), /mapping_method must be/);
});

test('normalizeNotes allows blank and caps length', () => {
  assert.equal(normalizeNotes(undefined), null);
  assert.equal(normalizeNotes('  hi  '), 'hi');
  assert.throws(() => normalizeNotes('x'.repeat(2001)), /limited to/);
});

test('normalizeSyncStatus accepts only known values', () => {
  assert.equal(normalizeSyncStatus('pending'), 'pending');
  assert.throws(() => normalizeSyncStatus('syncing'), /last_sync_status must be/);
});

// ---------- source input ----------

test('normalizeSourceInput builds a clean record from a full request body', () => {
  const result = normalizeSourceInput({
    provider_name: 'Mercer',
    mapping_method: 'custom_mapping',
    credentials_configured: true,
    enabled: true,
    notes: 'Comp survey, annual refresh',
  });
  assert.deepEqual(result, {
    provider_name: 'Mercer',
    mapping_method: 'custom_mapping',
    credentials_configured: true,
    enabled: true,
    notes: 'Comp survey, annual refresh',
  });
});

test('normalizeSourceInput defaults optional fields and coerces booleans', () => {
  const result = normalizeSourceInput({ provider_name: 'Payscale' });
  assert.equal(result.mapping_method, 'manual');
  assert.equal(result.credentials_configured, false);
  assert.equal(result.enabled, false);
  assert.equal(result.notes, null);
});

test('normalizeSourceInput rejects a missing provider_name even with everything else valid', () => {
  assert.throws(() => normalizeSourceInput({ mapping_method: 'manual' }), /required/);
});

// ---------- threshold ----------

test('normalizeThresholdPct defaults to 10 and accepts a valid custom value', () => {
  assert.equal(normalizeThresholdPct(undefined), 10);
  assert.equal(normalizeThresholdPct(''), 10);
  assert.equal(normalizeThresholdPct('15'), 15);
  assert.equal(normalizeThresholdPct(1), 1);
  assert.equal(normalizeThresholdPct(100), 100);
});

test('normalizeThresholdPct rejects out-of-range or non-numeric values', () => {
  assert.throws(() => normalizeThresholdPct(0), /threshold_pct must be/);
  assert.throws(() => normalizeThresholdPct(101), /threshold_pct must be/);
  assert.throws(() => normalizeThresholdPct('abc'), /threshold_pct must be/);
  assert.throws(() => normalizeThresholdPct(-5), /threshold_pct must be/);
});

// ---------- compareBandsToMarket ----------

const band = (overrides = {}) => ({
  grade_id: 'g1', code: 'E3', name: 'Engineer III', currency: 'USD', min: 90000, mid: 100000, max: 110000, ...overrides,
});

const mark = (overrides = {}) => ({
  role: 'Software Engineer', level: 'E3', location: 'Remote', currency: 'USD', p25: 90000, p50: 100000, p75: 110000, p90: 120000, ...overrides,
});

test('compareBandsToMarket flags a band in range when mid matches market p50', () => {
  const result = compareBandsToMarket([band()], [mark()]);
  assert.equal(result.threshold_pct, 10);
  const row = result.bands[0];
  assert.equal(row.flag, 'in_range');
  assert.equal(row.mid_vs_market, 1);
  assert.equal(row.market_p50, 100000);
  assert.equal(row.market_p90, 120000);
  assert.equal(row.matches, 1);
  assert.deepEqual(result.summary, { total: 1, below_market: 0, above_market: 0, in_range: 1, missing_data: 0 });
});

test('compareBandsToMarket flags below_market when the band pays well under the threshold', () => {
  const result = compareBandsToMarket([band({ mid: 85000 })], [mark()]);
  assert.equal(result.bands[0].flag, 'below_market');
  assert.equal(result.bands[0].mid_vs_market, 0.85);
});

test('compareBandsToMarket flags above_market when the band pays well over the threshold', () => {
  const result = compareBandsToMarket([band({ mid: 120000 })], [mark()]);
  assert.equal(result.bands[0].flag, 'above_market');
  assert.equal(result.bands[0].mid_vs_market, 1.2);
});

test('compareBandsToMarket treats the threshold boundary itself as out of range (inclusive <=, >=)', () => {
  // 10% threshold: a ratio clearly inside (0.95) stays in_range; exactly at the boundary (0.90) flips
  const justInside = compareBandsToMarket([band({ mid: 95000 })], [mark()]).bands[0];
  assert.equal(justInside.flag, 'in_range');
  const atLowerBound = compareBandsToMarket([band({ mid: 90000 })], [mark()]).bands[0];
  assert.equal(atLowerBound.flag, 'below_market');
});

test('compareBandsToMarket respects a custom threshold_pct', () => {
  const result = compareBandsToMarket([band({ mid: 94000 })], [mark()], { thresholdPct: 5 });
  // ratio 0.94 is outside a tight +-5% band but would be in_range under the default 10%
  assert.equal(result.bands[0].flag, 'below_market');
  const wider = compareBandsToMarket([band({ mid: 94000 })], [mark()], { thresholdPct: 10 });
  assert.equal(wider.bands[0].flag, 'in_range');
});

test('compareBandsToMarket flags missing_data when no benchmark matches the band', () => {
  const result = compareBandsToMarket([band({ code: 'E9', name: 'No such level' })], [mark()]);
  assert.equal(result.bands[0].flag, 'missing_data');
  assert.equal(result.bands[0].market_p50, null);
  assert.equal(result.bands[0].matches, 0);
  assert.equal(result.summary.missing_data, 1);
});

test('compareBandsToMarket flags missing_data when the band itself has no mid amount yet', () => {
  const result = compareBandsToMarket([band({ mid: null })], [mark()]);
  assert.equal(result.bands[0].flag, 'missing_data');
});

test('compareBandsToMarket matches on grade name when the benchmark level is the name, not the code', () => {
  const result = compareBandsToMarket([band()], [mark({ level: 'Engineer III' })]);
  assert.equal(result.bands[0].flag, 'in_range');
  assert.equal(result.bands[0].matches, 1);
});

test('compareBandsToMarket averages multiple matching benchmark rows', () => {
  const result = compareBandsToMarket([band()], [mark({ p50: 95000 }), mark({ p50: 105000 })]);
  assert.equal(result.bands[0].market_p50, 100000);
  assert.equal(result.bands[0].matches, 2);
});

test('compareBandsToMarket ignores benchmarks in a different currency', () => {
  const result = compareBandsToMarket([band()], [mark({ currency: 'EUR' })]);
  assert.equal(result.bands[0].flag, 'missing_data');
});

test('compareBandsToMarket matches a level-less benchmark against every grade in that currency', () => {
  const result = compareBandsToMarket([band(), band({ grade_id: 'g2', code: 'E4', name: 'Engineer IV' })], [mark({ level: null })]);
  assert.equal(result.bands[0].matches, 1);
  assert.equal(result.bands[1].matches, 1);
});

test('compareBandsToMarket applies an exact location filter, excluding benchmarks without a location', () => {
  const remote = compareBandsToMarket([band()], [mark({ location: 'Remote' }), mark({ location: null, p50: 50000 })], { location: 'Remote' });
  assert.equal(remote.bands[0].matches, 1);
  assert.equal(remote.bands[0].market_p50, 100000);
});

test('compareBandsToMarket location filter is case-insensitive', () => {
  const result = compareBandsToMarket([band()], [mark({ location: 'remote' })], { location: 'REMOTE' });
  assert.equal(result.bands[0].matches, 1);
});

test('compareBandsToMarket returns an empty, well-shaped result for no bands', () => {
  const result = compareBandsToMarket([], [mark()]);
  assert.deepEqual(result.bands, []);
  assert.deepEqual(result.summary, { total: 0, below_market: 0, above_market: 0, in_range: 0, missing_data: 0 });
});
