const test = require('node:test');
const assert = require('node:assert/strict');
const {
  engagementCounts,
  engagementRates,
  costPerResult,
  statsFromJsonb,
  attributedRevenue,
  campaignRoi,
  campaignReport,
  trendByDay,
  summarize
} = require('./marketing-analytics-calc');

// ---------- engagementCounts ----------

test('engagementCounts is all zero for no sends', () => {
  assert.deepEqual(engagementCounts([]), { sent: 0, delivered: 0, opened: 0, clicked: 0, bounced: 0, unsubscribed: 0, complained: 0 });
  assert.deepEqual(engagementCounts(undefined), { sent: 0, delivered: 0, opened: 0, clicked: 0, bounced: 0, unsubscribed: 0, complained: 0 });
});

test('engagementCounts counts a row under a bucket only when that timestamp is set', () => {
  const sends = [
    { sent_at: '2026-12-01T00:00:00Z', delivered_at: '2026-12-01T00:01:00Z', opened_at: '2026-12-01T01:00:00Z', clicked_at: '2026-12-01T01:05:00Z', bounced_at: null, unsubscribed_at: null, complained_at: null },
    { sent_at: '2026-12-01T00:00:00Z', delivered_at: null, opened_at: null, clicked_at: null, bounced_at: '2026-12-01T00:01:00Z', unsubscribed_at: null, complained_at: null },
    { sent_at: null, delivered_at: null, opened_at: null, clicked_at: null, bounced_at: null, unsubscribed_at: null, complained_at: null }
  ];
  assert.deepEqual(engagementCounts(sends), { sent: 2, delivered: 1, opened: 1, clicked: 1, bounced: 1, unsubscribed: 0, complained: 0 });
});

// ---------- engagementRates ----------

test('engagementRates is null (not zero) for every rate when sent is 0', () => {
  const rates = engagementRates({ sent: 0, delivered: 0, opened: 0, clicked: 0, bounced: 0, unsubscribed: 0, complained: 0 });
  assert.deepEqual(rates, { open_rate: null, click_rate: null, click_to_open_rate: null, bounce_rate: null, unsubscribe_rate: null });
});

test('engagementRates computes shares of sent, and click_to_open as a share of opened', () => {
  const rates = engagementRates({ sent: 10, delivered: 9, opened: 4, clicked: 2, bounced: 1, unsubscribed: 1, complained: 0 });
  assert.equal(rates.open_rate, 0.4);
  assert.equal(rates.click_rate, 0.2);
  assert.equal(rates.click_to_open_rate, 0.5);
  assert.equal(rates.bounce_rate, 0.1);
  assert.equal(rates.unsubscribe_rate, 0.1);
});

test('engagementRates leaves click_to_open_rate null when nothing was opened', () => {
  const rates = engagementRates({ sent: 5, delivered: 5, opened: 0, clicked: 0, bounced: 0, unsubscribed: 0, complained: 0 });
  assert.equal(rates.click_to_open_rate, null);
});

// ---------- costPerResult ----------

test('costPerResult is null when the count is 0', () => {
  assert.equal(costPerResult(150, 0), null);
});

test('costPerResult divides cost by count and rounds to cents', () => {
  assert.equal(costPerResult(150, 16), 9.38);
});

// ---------- statsFromJsonb ----------

test('statsFromJsonb returns an empty object for an empty or missing stats column', () => {
  assert.deepEqual(statsFromJsonb({}), {});
  assert.deepEqual(statsFromJsonb(null), {});
  assert.deepEqual(statsFromJsonb(undefined), {});
});

test('statsFromJsonb only keeps known numeric keys, never invents one', () => {
  assert.deepEqual(statsFromJsonb({ sent: 5, opened: 2, color: 'blue', clicked: '3' }), { sent: 5, opened: 2 });
});

// ---------- attributedRevenue ----------

test('attributedRevenue is 0 with 0 deals for an empty list', () => {
  assert.deepEqual(attributedRevenue([]), { revenue: 0, deal_count: 0 });
});

test('attributedRevenue dedupes by deal id before summing, so one deal never counts twice', () => {
  const deals = [
    { id: 'deal-1', value: '12400.00' },
    { id: 'deal-1', value: '12400.00' },
    { id: 'deal-2', value: '5400.00' }
  ];
  assert.deepEqual(attributedRevenue(deals), { revenue: 17800, deal_count: 2 });
});

test('attributedRevenue skips rows with no id', () => {
  assert.deepEqual(attributedRevenue([{ value: 100 }, null]), { revenue: 0, deal_count: 0 });
});

// ---------- campaignRoi ----------

test('campaignRoi reports "cost only" when attribution was never attempted', () => {
  const roi = campaignRoi(150, 0, false);
  assert.equal(roi.attempted, false);
  assert.equal(roi.attributed_revenue, null);
  assert.equal(roi.roi_ratio, null);
  assert.match(roi.note, /cost only/);
});

test('campaignRoi reports undefined ratio (not zero, not Infinity) when cost is 0', () => {
  const roi = campaignRoi(0, 500, true);
  assert.equal(roi.attempted, true);
  assert.equal(roi.attributed_revenue, 500);
  assert.equal(roi.roi_ratio, null);
  assert.match(roi.note, /cost is 0/);
});

test('campaignRoi computes a ratio and percent when both cost and revenue are real', () => {
  const roi = campaignRoi(150, 450, true);
  assert.equal(roi.attempted, true);
  assert.equal(roi.attributed_revenue, 450);
  assert.equal(roi.roi_ratio, 3);
  assert.equal(roi.roi_pct, 200);
});

test('campaignRoi computes a sub-1 ratio and negative percent when revenue is below cost', () => {
  const roi = campaignRoi(150, 50, true);
  assert.equal(roi.roi_ratio, 0.33);
  assert.equal(roi.roi_pct, -66.67);
});

// ---------- campaignReport ----------

const baseCampaign = (overrides = {}) => ({
  id: 'camp-1',
  name: 'Autumn restock',
  channel: 'email',
  status: 'sent',
  utm_campaign: 'autumn-restock',
  recipients: 16,
  cost: '150.00',
  sent_at: '2026-10-30T22:55:30Z',
  ...overrides
});

test('campaignReport with no utm_campaign never attempts attribution', () => {
  const report = campaignReport(baseCampaign({ utm_campaign: null }), { sends: [], attributedDeals: [] });
  assert.equal(report.roi.attempted, false);
  assert.equal(report.roi.attributed_revenue, null);
});

test('campaignReport rolls up sends into engagement, rates, and cost-per-result', () => {
  const sends = [
    { sent_at: '2026-10-30T23:00:00Z', opened_at: '2026-10-31T06:52:30Z', clicked_at: '2026-10-31T06:52:30Z' },
    { sent_at: '2026-10-30T23:00:00Z', opened_at: null, clicked_at: null },
    { sent_at: null }
  ];
  const report = campaignReport(baseCampaign(), { sends, attributedDeals: [] });
  assert.equal(report.engagement.sent, 2);
  assert.equal(report.engagement.opened, 1);
  assert.equal(report.rates.open_rate, 0.5);
  assert.equal(report.cost_per_send, 75);
  assert.equal(report.roi.attempted, true);
  assert.equal(report.roi.attributed_revenue, 0);
  assert.equal(report.roi.deal_count, 0);
});

test('campaignReport attaches real attributed revenue and a deal count when touches resolved to won deals', () => {
  const deals = [{ id: 'deal-a', value: 12400 }, { id: 'deal-b', value: 5400 }];
  const report = campaignReport(baseCampaign({ cost: '150.00' }), { sends: [], attributedDeals: deals });
  assert.equal(report.roi.attributed_revenue, 17800);
  assert.equal(report.roi.deal_count, 2);
  assert.equal(report.roi.roi_ratio, 118.67);
});

// ---------- trendByDay ----------

test('trendByDay ignores a send with no sent_at', () => {
  assert.deepEqual(trendByDay([{ sent_at: null }]), []);
});

test('trendByDay buckets by calendar date and counts opened/clicked within each day', () => {
  const sends = [
    { sent_at: '2026-12-01T08:00:00Z', opened_at: '2026-12-01T09:00:00Z', clicked_at: null },
    { sent_at: '2026-12-01T10:00:00Z', opened_at: null, clicked_at: null },
    { sent_at: '2026-12-02T08:00:00Z', opened_at: '2026-12-02T09:00:00Z', clicked_at: '2026-12-02T09:05:00Z' }
  ];
  assert.deepEqual(trendByDay(sends), [
    { date: '2026-12-01', sent: 2, opened: 1, clicked: 0 },
    { date: '2026-12-02', sent: 1, opened: 1, clicked: 1 }
  ]);
});

// ---------- summarize ----------

test('summarize totals engagement across campaigns and only ROI-aggregates attempted ones', () => {
  const campaigns = [
    campaignReport(baseCampaign({ id: 'c1', cost: '100.00' }), { sends: [{ sent_at: '2026-12-01T00:00:00Z', opened_at: '2026-12-01T01:00:00Z' }], attributedDeals: [{ id: 'd1', value: 300 }] }),
    campaignReport(baseCampaign({ id: 'c2', utm_campaign: null, cost: '50.00' }), { sends: [{ sent_at: '2026-12-01T00:00:00Z' }], attributedDeals: [] })
  ];
  const summary = summarize(campaigns);
  assert.equal(summary.campaign_count, 2);
  assert.equal(summary.campaigns_with_attribution, 1);
  assert.equal(summary.totals.sent, 2);
  assert.equal(summary.totals.opened, 1);
  assert.equal(summary.total_cost, 150);
  assert.equal(summary.total_attributed_revenue, 300);
  assert.equal(summary.overall_roi_ratio, 2);
});

test('summarize leaves attribution totals null when no campaign had a utm_campaign', () => {
  const campaigns = [campaignReport(baseCampaign({ utm_campaign: null }), { sends: [], attributedDeals: [] })];
  const summary = summarize(campaigns);
  assert.equal(summary.campaigns_with_attribution, 0);
  assert.equal(summary.total_attributed_revenue, null);
  assert.equal(summary.overall_roi_ratio, null);
});
