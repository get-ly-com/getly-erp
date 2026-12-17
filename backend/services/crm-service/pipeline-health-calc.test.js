const test = require('node:test');
const assert = require('node:assert/strict');
const {
  lastActivityTouch,
  hasOpenActivity,
  closeDatePushCount,
  scoreDeal,
  pipelineHealthReport
} = require('./pipeline-health-calc');

const DAY = 24 * 60 * 60 * 1000;
const NOW = Date.parse('2026-12-17T12:00:00Z');

const baseDeal = (overrides = {}) => ({
  id: 'deal-1',
  title: 'Website refresh',
  value: 1000,
  stage_id: 'stage-1',
  stage_name: 'Proposal',
  rot_days: 14,
  created_at: new Date(NOW - 30 * DAY).toISOString(),
  stage_changed_at: new Date(NOW - 2 * DAY).toISOString(),
  expected_close: '2027-01-01',
  last_touch: new Date(NOW - 2 * DAY).toISOString(),
  has_open_activity: true,
  close_date_pushes: 0,
  ...overrides
});

// ---------- lastActivityTouch ----------

test('lastActivityTouch returns null with no activities', () => {
  assert.equal(lastActivityTouch([]), null);
  assert.equal(lastActivityTouch(undefined), null);
});

test('lastActivityTouch ignores an automated activity\'s created_at but keeps its done_at', () => {
  const touch = lastActivityTouch([
    { done_at: null, created_at: '2026-12-01T00:00:00Z', automation_id: 'auto-1' },
    { done_at: '2026-12-05T00:00:00Z', created_at: '2026-12-01T00:00:00Z', automation_id: 'auto-1' }
  ]);
  assert.equal(touch, '2026-12-05T00:00:00.000Z');
});

test('lastActivityTouch picks the latest of several human-logged activities', () => {
  const touch = lastActivityTouch([
    { done_at: null, created_at: '2026-12-01T00:00:00Z', automation_id: null },
    { done_at: null, created_at: '2026-12-10T00:00:00Z', automation_id: null }
  ]);
  assert.equal(touch, '2026-12-10T00:00:00.000Z');
});

// ---------- hasOpenActivity ----------

test('hasOpenActivity is false when every activity is done or there are none', () => {
  assert.equal(hasOpenActivity([]), false);
  assert.equal(hasOpenActivity([{ done_at: '2026-12-01T00:00:00Z' }]), false);
});

test('hasOpenActivity is true when at least one activity has no done_at', () => {
  assert.equal(hasOpenActivity([{ done_at: '2026-12-01T00:00:00Z' }, { done_at: null }]), true);
});

// ---------- closeDatePushCount ----------

test('closeDatePushCount ignores the first history row (nothing to have slipped from)', () => {
  const count = closeDatePushCount([{ from_close: null, to_close: '2027-01-01' }]);
  assert.equal(count, 0);
});

test('closeDatePushCount counts a close date moving later, not earlier', () => {
  const count = closeDatePushCount([
    { from_close: '2027-01-01', to_close: '2027-01-15' }, // push
    { from_close: '2027-01-15', to_close: '2027-01-10' }, // pulled in, not a push
    { from_close: '2027-01-10', to_close: '2027-02-01' } // push
  ]);
  assert.equal(count, 2);
});

// ---------- scoreDeal: one signal at a time ----------

test('scoreDeal gives a clean deal a healthy band and no flags', () => {
  const result = scoreDeal(baseDeal(), { totalOpenValue: 10000, nowMs: NOW });
  assert.equal(result.score, 100);
  assert.equal(result.band, 'healthy');
  assert.deepEqual(result.flags, []);
});

test('scoreDeal flags stalled when idle longer than the stage\'s rot_days', () => {
  const deal = baseDeal({ last_touch: new Date(NOW - 20 * DAY).toISOString(), stage_changed_at: new Date(NOW - 20 * DAY).toISOString() });
  const result = scoreDeal(deal, { totalOpenValue: 10000, nowMs: NOW });
  const ids = result.flags.map((f) => f.id);
  assert.ok(ids.includes('stalled'));
});

test('scoreDeal falls back to the default stall threshold when rot_days is null', () => {
  const deal = baseDeal({ rot_days: null, last_touch: new Date(NOW - 10 * DAY).toISOString(), stage_changed_at: new Date(NOW - 10 * DAY).toISOString() });
  const healthy = scoreDeal(deal, { totalOpenValue: 10000, nowMs: NOW });
  assert.ok(!healthy.flags.some((f) => f.id === 'stalled')); // 10 days < default 14

  const stale = scoreDeal(baseDeal({ rot_days: null, last_touch: new Date(NOW - 20 * DAY).toISOString(), stage_changed_at: new Date(NOW - 20 * DAY).toISOString() }), { totalOpenValue: 10000, nowMs: NOW });
  assert.ok(stale.flags.some((f) => f.id === 'stalled')); // 20 days > default 14
  assert.ok(stale.flags.some((f) => f.id === 'aging_unknown' && f.informational));
});

test('scoreDeal flags aging_in_stage when time in stage exceeds rot_days, even if recently touched', () => {
  const deal = baseDeal({ stage_changed_at: new Date(NOW - 30 * DAY).toISOString(), last_touch: new Date(NOW - 1 * DAY).toISOString() });
  const result = scoreDeal(deal, { totalOpenValue: 10000, nowMs: NOW });
  assert.ok(result.flags.some((f) => f.id === 'aging_in_stage'));
  assert.ok(!result.flags.some((f) => f.id === 'stalled')); // touched recently, so not stalled
});

test('scoreDeal flags slipping_close only once the close date has been pushed out twice', () => {
  const oncePushed = scoreDeal(baseDeal({ close_date_pushes: 1 }), { totalOpenValue: 10000, nowMs: NOW });
  assert.ok(!oncePushed.flags.some((f) => f.id === 'slipping_close'));

  const twicePushed = scoreDeal(baseDeal({ close_date_pushes: 2 }), { totalOpenValue: 10000, nowMs: NOW });
  assert.ok(twicePushed.flags.some((f) => f.id === 'slipping_close'));
});

test('scoreDeal flags missing_close_date and missing_next_step independently', () => {
  const noClose = scoreDeal(baseDeal({ expected_close: null }), { totalOpenValue: 10000, nowMs: NOW });
  assert.ok(noClose.flags.some((f) => f.id === 'missing_close_date'));
  assert.ok(!noClose.flags.some((f) => f.id === 'missing_next_step'));

  const noNext = scoreDeal(baseDeal({ has_open_activity: false }), { totalOpenValue: 10000, nowMs: NOW });
  assert.ok(noNext.flags.some((f) => f.id === 'missing_next_step'));
  assert.ok(!noNext.flags.some((f) => f.id === 'missing_close_date'));
});

test('scoreDeal flags concentration_risk when a deal is a large share of total open pipeline value', () => {
  const big = scoreDeal(baseDeal({ value: 3000 }), { totalOpenValue: 10000, nowMs: NOW });
  assert.ok(big.flags.some((f) => f.id === 'concentration_risk'));

  const small = scoreDeal(baseDeal({ value: 500 }), { totalOpenValue: 10000, nowMs: NOW });
  assert.ok(!small.flags.some((f) => f.id === 'concentration_risk'));
});

test('scoreDeal never flags concentration_risk when total open pipeline value is zero', () => {
  const result = scoreDeal(baseDeal({ value: 0 }), { totalOpenValue: 0, nowMs: NOW });
  assert.ok(!result.flags.some((f) => f.id === 'concentration_risk'));
});

test('scoreDeal bands drop from healthy to at_risk to stalled as more signals stack up', () => {
  const healthy = scoreDeal(baseDeal(), { totalOpenValue: 10000, nowMs: NOW });
  assert.equal(healthy.band, 'healthy');

  const atRisk = scoreDeal(baseDeal({ expected_close: null, has_open_activity: false }), { totalOpenValue: 10000, nowMs: NOW });
  assert.equal(atRisk.score, 80);
  assert.equal(atRisk.band, 'healthy'); // 80 >= 70 still healthy with just two 10-point flags

  const stalled = scoreDeal(baseDeal({
    last_touch: new Date(NOW - 40 * DAY).toISOString(),
    stage_changed_at: new Date(NOW - 40 * DAY).toISOString(),
    close_date_pushes: 2,
    expected_close: null,
    has_open_activity: false,
    value: 4000
  }), { totalOpenValue: 10000, nowMs: NOW });
  assert.ok(stalled.score < 40);
  assert.equal(stalled.band, 'stalled');
});

// ---------- pipelineHealthReport: aggregate ----------

test('pipelineHealthReport summarizes band counts, percentages and value at risk', () => {
  const deals = [
    baseDeal({ id: 'a', value: 1000 }), // healthy
    baseDeal({ id: 'b', value: 2000, expected_close: null, has_open_activity: false }), // healthy at 80
    baseDeal({
      id: 'c',
      value: 7000,
      last_touch: new Date(NOW - 40 * DAY).toISOString(),
      stage_changed_at: new Date(NOW - 40 * DAY).toISOString(),
      close_date_pushes: 2,
      expected_close: null,
      has_open_activity: false
    }) // stalled
  ];
  const report = pipelineHealthReport(deals, { now: NOW });

  assert.equal(report.summary.total_open_deals, 3);
  assert.equal(report.summary.total_open_value, 10000);
  assert.equal(report.summary.healthy_count, 2);
  assert.equal(report.summary.stalled_count, 1);
  assert.equal(report.summary.at_risk_count, 0);
  assert.equal(report.summary.value_at_risk, 7000);
  assert.equal(report.summary.value_at_risk_pct, 70);
  assert.equal(report.deals.length, 3);
});

test('pipelineHealthReport handles an empty pipeline without dividing by zero', () => {
  const report = pipelineHealthReport([], { now: NOW });
  assert.equal(report.summary.total_open_deals, 0);
  assert.equal(report.summary.total_open_value, 0);
  assert.equal(report.summary.healthy_pct, 0);
  assert.equal(report.summary.value_at_risk_pct, 0);
  assert.deepEqual(report.deals, []);
});

test('pipelineHealthReport counts deals whose stage has no rot_days as missing stage duration', () => {
  const report = pipelineHealthReport([baseDeal({ rot_days: null })], { now: NOW });
  assert.equal(report.summary.deals_missing_stage_duration, 1);
});
