// Win/loss analysis for closed deals (crm.deals whose stage kind is 'won' or 'lost').
// Pure and deterministic: no database, no clock. Money is summed in whole cents so
// rates and averages do not drift from floating point.
//
// crm.deals already carries everything this needs: value, source, owner_id, lost_reason
// (free text; crm.lost_reasons holds the tenant's own picklist of suggestions for it),
// created_at and closed_at, plus the stage's kind ('open' | 'won' | 'lost') and the
// linked company's industry. Nothing was missing, so no new column was added.

const SIZE_BANDS = [
  { name: '0-1k', max: 1000 },
  { name: '1k-5k', max: 5000 },
  { name: '5k-25k', max: 25000 },
  { name: '25k-100k', max: 100000 },
  { name: '100k+', max: Infinity }
];
const SIZE_BAND_NAMES = SIZE_BANDS.map((band) => band.name);
const SEGMENT_TYPES = ['industry', 'size_band', 'source', 'owner_id'];
const UNKNOWN = 'unknown';

const toCents = (value) => {
  const number = Number(value);
  return Number.isFinite(number) ? Math.round(number * 100) : 0;
};
const fromCents = (cents) => cents / 100;

const sizeBand = (value) => {
  const cents = toCents(value);
  if (cents <= 0 && (value === null || value === undefined || value === '')) return UNKNOWN;
  for (const band of SIZE_BANDS) {
    if (cents <= toCents(band.max)) return band.name;
  }
  return SIZE_BANDS[SIZE_BANDS.length - 1].name;
};

// Whole days between two ISO-ish timestamps/dates, or null if either is missing or the
// result would be negative (closed before it was created is bad data, not a 0-day cycle).
const cycleDays = (createdAt, closedAt) => {
  if (!createdAt || !closedAt) return null;
  const start = new Date(createdAt).getTime();
  const end = new Date(closedAt).getTime();
  if (!Number.isFinite(start) || !Number.isFinite(end) || end < start) return null;
  return Math.round((end - start) / 86400000);
};

const round1 = (value) => Math.round(value * 10) / 10;
const round2 = (value) => Math.round(value * 100) / 100;
const pct = (count, total) => (total ? round1((count / total) * 100) : 0);

const average = (values) => (values.length ? round1(values.reduce((sum, v) => sum + v, 0) / values.length) : null);

const emptyBucket = () => ({ closed: 0, won: 0, lost: 0, wonValue: 0, lostValue: 0, wonCycles: [], lostCycles: [] });

const addToBucket = (bucket, deal) => {
  bucket.closed += 1;
  if (deal.outcome === 'won') {
    bucket.won += 1;
    bucket.wonValue += toCents(deal.value);
    if (deal.cycle_days !== null) bucket.wonCycles.push(deal.cycle_days);
  } else {
    bucket.lost += 1;
    bucket.lostValue += toCents(deal.value);
    if (deal.cycle_days !== null) bucket.lostCycles.push(deal.cycle_days);
  }
};

const shapeBucket = (bucket) => ({
  closed: bucket.closed,
  won: bucket.won,
  lost: bucket.lost,
  win_rate_pct: pct(bucket.won, bucket.closed),
  won_value: fromCents(bucket.wonValue),
  lost_value: fromCents(bucket.lostValue),
  avg_cycle_days_won: average(bucket.wonCycles),
  avg_cycle_days_lost: average(bucket.lostCycles)
});

// deals: rows already filtered to closed (stage kind 'won' or 'lost') with
// { id, value, source, owner_id, lost_reason, industry, created_at, closed_at, stage_kind }.
// A deal with an unrecognised stage_kind is ignored rather than guessed at.
const buildWinLossReport = (deals) => {
  const closed = (deals || [])
    .filter((deal) => deal.stage_kind === 'won' || deal.stage_kind === 'lost')
    .map((deal) => ({
      ...deal,
      outcome: deal.stage_kind,
      cycle_days: cycleDays(deal.created_at, deal.closed_at)
    }));

  const overall = emptyBucket();
  for (const deal of closed) addToBucket(overall, deal);

  const segmentValue = (type, deal) => {
    if (type === 'industry') return deal.industry || UNKNOWN;
    if (type === 'size_band') return sizeBand(deal.value);
    if (type === 'source') return deal.source || UNKNOWN;
    return deal.owner_id || UNKNOWN;
  };

  const segments = {};
  for (const type of SEGMENT_TYPES) {
    const buckets = new Map();
    for (const deal of closed) {
      const key = segmentValue(type, deal);
      if (!buckets.has(key)) buckets.set(key, emptyBucket());
      addToBucket(buckets.get(key), deal);
    }
    segments[type] = [...buckets.entries()]
      .map(([value, bucket]) => ({ value, ...shapeBucket(bucket) }))
      .sort((a, b) => (b.closed - a.closed) || (a.value < b.value ? -1 : a.value > b.value ? 1 : 0));
  }

  const lostDeals = closed.filter((deal) => deal.outcome === 'lost');
  const reasonCounts = new Map();
  let lostWithReason = 0;
  for (const deal of lostDeals) {
    const reason = typeof deal.lost_reason === 'string' ? deal.lost_reason.trim() : '';
    if (!reason) continue;
    lostWithReason += 1;
    reasonCounts.set(reason, (reasonCounts.get(reason) || 0) + 1);
  }
  const lost_reasons = [...reasonCounts.entries()]
    .map(([reason, count]) => ({ reason, count, pct_of_lost: pct(count, lostDeals.length) }))
    .sort((a, b) => (b.count - a.count) || (a.reason < b.reason ? -1 : 1));

  return {
    overall: {
      ...shapeBucket(overall),
      lost_with_reason: lostWithReason,
      lost_without_reason: lostDeals.length - lostWithReason
    },
    by_segment: segments,
    lost_reasons
  };
};

module.exports = {
  SIZE_BAND_NAMES,
  SEGMENT_TYPES,
  sizeBand,
  cycleDays,
  buildWinLossReport
};
