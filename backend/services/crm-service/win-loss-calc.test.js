const test = require('node:test');
const assert = require('node:assert/strict');
const { sizeBand, cycleDays, buildWinLossReport } = require('./win-loss-calc');

// ---------- helpers ----------

test('sizeBand buckets a deal value into the right band', () => {
  assert.equal(sizeBand(0), '0-1k');
  assert.equal(sizeBand(999), '0-1k');
  assert.equal(sizeBand(1000), '0-1k');
  assert.equal(sizeBand(1000.01), '1k-5k');
  assert.equal(sizeBand(5000), '1k-5k');
  assert.equal(sizeBand(25000), '5k-25k');
  assert.equal(sizeBand(100000), '25k-100k');
  assert.equal(sizeBand(100000.01), '100k+');
});

test('sizeBand treats a missing value as unknown, not zero', () => {
  assert.equal(sizeBand(null), 'unknown');
  assert.equal(sizeBand(undefined), 'unknown');
  assert.equal(sizeBand(''), 'unknown');
});

test('cycleDays returns whole days between created and closed', () => {
  assert.equal(cycleDays('2026-01-01', '2026-01-11'), 10);
  assert.equal(cycleDays('2026-01-01T00:00:00', '2026-01-01T12:00:00'), 1); // rounds, not floors
});

test('cycleDays is null when a date is missing or closed is before created', () => {
  assert.equal(cycleDays(null, '2026-01-11'), null);
  assert.equal(cycleDays('2026-01-11', undefined), null);
  assert.equal(cycleDays('2026-01-11', '2026-01-01'), null);
});

// ---------- buildWinLossReport: red before green — start from a report with no deals ----------

test('buildWinLossReport on no deals returns zeroed totals, not a crash', () => {
  const report = buildWinLossReport([]);
  assert.deepEqual(report.overall, {
    closed: 0, won: 0, lost: 0, win_rate_pct: 0, won_value: 0, lost_value: 0,
    avg_cycle_days_won: null, avg_cycle_days_lost: null, lost_with_reason: 0, lost_without_reason: 0
  });
  assert.deepEqual(report.lost_reasons, []);
  for (const type of ['industry', 'size_band', 'source', 'owner_id']) assert.deepEqual(report.by_segment[type], []);
});

test('buildWinLossReport ignores deals that are still open', () => {
  const deals = [
    { stage_kind: 'open', value: 100, created_at: '2026-01-01', closed_at: null },
    { stage_kind: 'won', value: 100, created_at: '2026-01-01', closed_at: '2026-01-10' }
  ];
  const report = buildWinLossReport(deals);
  assert.equal(report.overall.closed, 1);
  assert.equal(report.overall.won, 1);
});

test('buildWinLossReport computes overall win rate and value totals', () => {
  const deals = [
    { stage_kind: 'won', value: 1000, created_at: '2026-01-01', closed_at: '2026-01-11' },
    { stage_kind: 'won', value: 2000, created_at: '2026-01-01', closed_at: '2026-01-21' },
    { stage_kind: 'lost', value: 500, created_at: '2026-01-01', closed_at: '2026-01-06' }
  ];
  const report = buildWinLossReport(deals);
  assert.equal(report.overall.closed, 3);
  assert.equal(report.overall.won, 2);
  assert.equal(report.overall.lost, 1);
  assert.equal(report.overall.win_rate_pct, 66.7);
  assert.equal(report.overall.won_value, 3000);
  assert.equal(report.overall.lost_value, 500);
});

test('buildWinLossReport keeps money in cents internally so totals do not drift', () => {
  const deals = [
    { stage_kind: 'won', value: 10.1, created_at: '2026-01-01', closed_at: '2026-01-02' },
    { stage_kind: 'won', value: 10.2, created_at: '2026-01-01', closed_at: '2026-01-02' },
    { stage_kind: 'won', value: 10.3, created_at: '2026-01-01', closed_at: '2026-01-02' }
  ];
  const report = buildWinLossReport(deals);
  assert.equal(report.overall.won_value, 30.6);
});

test('buildWinLossReport averages sales-cycle length separately for won and lost', () => {
  const deals = [
    { stage_kind: 'won', value: 100, created_at: '2026-01-01', closed_at: '2026-01-11' }, // 10
    { stage_kind: 'won', value: 100, created_at: '2026-01-01', closed_at: '2026-01-21' }, // 20
    { stage_kind: 'lost', value: 100, created_at: '2026-01-01', closed_at: '2026-01-02' } // 1
  ];
  const report = buildWinLossReport(deals);
  assert.equal(report.overall.avg_cycle_days_won, 15);
  assert.equal(report.overall.avg_cycle_days_lost, 1);
});

test('buildWinLossReport excludes deals with no usable cycle from the average', () => {
  const deals = [
    { stage_kind: 'won', value: 100, created_at: null, closed_at: '2026-01-11' },
    { stage_kind: 'won', value: 100, created_at: '2026-01-01', closed_at: '2026-01-21' } // 20
  ];
  const report = buildWinLossReport(deals);
  assert.equal(report.overall.avg_cycle_days_won, 20);
});

test('buildWinLossReport breaks win rate down by industry, size band, source and owner', () => {
  const deals = [
    { stage_kind: 'won', value: 500, source: 'referral', owner_id: 'u1', industry: 'plumbing', created_at: '2026-01-01', closed_at: '2026-01-05' },
    { stage_kind: 'lost', value: 500, source: 'referral', owner_id: 'u1', industry: 'plumbing', created_at: '2026-01-01', closed_at: '2026-01-05' },
    { stage_kind: 'won', value: 2000000, source: 'ads', owner_id: 'u2', industry: 'electrical', created_at: '2026-01-01', closed_at: '2026-01-05' }
  ];
  const report = buildWinLossReport(deals);

  const plumbing = report.by_segment.industry.find((s) => s.value === 'plumbing');
  assert.equal(plumbing.closed, 2);
  assert.equal(plumbing.win_rate_pct, 50);

  const bigBand = report.by_segment.size_band.find((s) => s.value === '100k+');
  assert.equal(bigBand.closed, 1);
  assert.equal(bigBand.win_rate_pct, 100);

  const referral = report.by_segment.source.find((s) => s.value === 'referral');
  assert.equal(referral.closed, 2);

  const u2 = report.by_segment.owner_id.find((s) => s.value === 'u2');
  assert.equal(u2.won, 1);
});

test('buildWinLossReport buckets industry, source and owner gaps as unknown, not dropped', () => {
  const deals = [{ stage_kind: 'lost', value: 100, source: null, owner_id: null, industry: null, created_at: '2026-01-01', closed_at: '2026-01-02' }];
  const report = buildWinLossReport(deals);
  assert.equal(report.by_segment.industry[0].value, 'unknown');
  assert.equal(report.by_segment.source[0].value, 'unknown');
  assert.equal(report.by_segment.owner_id[0].value, 'unknown');
});

test('buildWinLossReport ranks lost reasons by frequency, most common first', () => {
  const deals = [
    { stage_kind: 'lost', value: 100, lost_reason: 'price', created_at: '2026-01-01', closed_at: '2026-01-02' },
    { stage_kind: 'lost', value: 100, lost_reason: 'price', created_at: '2026-01-01', closed_at: '2026-01-02' },
    { stage_kind: 'lost', value: 100, lost_reason: 'competitor', created_at: '2026-01-01', closed_at: '2026-01-02' },
    { stage_kind: 'lost', value: 100, lost_reason: '  ', created_at: '2026-01-01', closed_at: '2026-01-02' },
    { stage_kind: 'lost', value: 100, lost_reason: null, created_at: '2026-01-01', closed_at: '2026-01-02' },
    { stage_kind: 'won', value: 100, lost_reason: 'price', created_at: '2026-01-01', closed_at: '2026-01-02' }
  ];
  const report = buildWinLossReport(deals);
  assert.deepEqual(report.lost_reasons, [
    { reason: 'price', count: 2, pct_of_lost: 40 },
    { reason: 'competitor', count: 1, pct_of_lost: 20 }
  ]);
  assert.equal(report.overall.lost_with_reason, 3);
  assert.equal(report.overall.lost_without_reason, 2);
});

test('buildWinLossReport ignores a deal whose stage kind is not won or lost', () => {
  const deals = [{ stage_kind: null, value: 100, created_at: '2026-01-01', closed_at: '2026-01-02' }];
  assert.equal(buildWinLossReport(deals).overall.closed, 0);
});
