// Deterministic, rule-based marketing analytics: a reporting rollup over data the service
// already writes (marketing.campaigns, marketing.sends, marketing.touches, marketing.spend) and
// already reads (crm.leads, crm.deals). No AI/ML, no sentiment/content scoring -- every number
// below is a plain count, sum, or ratio over real columns.
//
// Gap register: "Marketing analytics" (category 27) and "Campaign ROI tracking advanced"
// (category 28). Prior waves (6420/6421) wired campaign/journey and channel-campaign CRUD but
// deliberately left analytics/attribution out -- this wave adds the read-only rollup.
//
// ENGAGEMENT: marketing.campaigns itself carries no opened/clicked/converted counts -- those
// only exist per-recipient on marketing.sends (sent_at/delivered_at/opened_at/clicked_at/
// bounced_at/unsubscribed_at/complained_at), which is what this module actually counts.
// marketing.mms_campaigns and marketing.push_campaigns carry a `stats` jsonb column, but on the
// live database every row's `stats` is empty -- so this module reads it defensively (whatever
// keys exist) rather than assuming a shape, and never fabricates a count that isn't there.
//
// ATTRIBUTION: marketing.touches is the only table that actually links a campaign to a CRM
// record -- it carries both `campaign_id` (a real FK, rarely populated on the live data) and
// `utm_campaign` (free text, matched against marketing.campaigns.utm_campaign). A touch may
// carry a lead_id or a contact_id. From there:
//   - lead_id -> crm.leads.converted_deal_id -> crm.deals (only if that lead has converted)
//   - contact_id -> crm.deals.contact_id (deals filed directly against that contact)
// This is a real, working link on the live database (verified against live rows before writing
// this code), but it is NOT a guaranteed one-to-one attribution: utm_campaign is free text (two
// different things can share a value, or a typo can silently break the match), a single deal can
// be reached through more than one campaign's touches (multi-touch), and a touch with neither
// campaign_id nor utm_campaign is simply unattributable. Callers must pass `attempted: true` only
// when the campaign actually has a utm_campaign to match against; otherwise report ROI as
// "cost only, no attributed revenue data exists yet" rather than inventing a zero.

const round2 = (value) => Math.round((Number(value) || 0) * 100) / 100;
const round4 = (value) => Math.round((Number(value) || 0) * 10000) / 10000;

const rate = (numerator, denominator) => (denominator > 0 ? round4(numerator / denominator) : null);

// sends: marketing.sends rows for one campaign: [{ sent_at, delivered_at, opened_at, clicked_at,
// bounced_at, unsubscribed_at, complained_at }]. Counts a row under a bucket when that timestamp
// column is set -- that is the only signal marketing.sends actually carries.
const engagementCounts = (sends) => {
  const counts = { sent: 0, delivered: 0, opened: 0, clicked: 0, bounced: 0, unsubscribed: 0, complained: 0 };
  for (const send of sends || []) {
    if (send.sent_at) counts.sent += 1;
    if (send.delivered_at) counts.delivered += 1;
    if (send.opened_at) counts.opened += 1;
    if (send.clicked_at) counts.clicked += 1;
    if (send.bounced_at) counts.bounced += 1;
    if (send.unsubscribed_at) counts.unsubscribed += 1;
    if (send.complained_at) counts.complained += 1;
  }
  return counts;
};

// Rates are always a share of `sent` (not `recipients` -- a recipient can be queued but never
// actually sent, e.g. the 'failed' rows seen on the live sends table), except click-to-open which
// is a share of `opened` since a click can only be observed after an open. Any rate with a zero
// denominator is null, not 0 -- "no data" and "zero percent" are different claims.
const engagementRates = (counts) => ({
  open_rate: rate(counts.opened, counts.sent),
  click_rate: rate(counts.clicked, counts.sent),
  click_to_open_rate: rate(counts.clicked, counts.opened),
  bounce_rate: rate(counts.bounced, counts.sent),
  unsubscribe_rate: rate(counts.unsubscribed, counts.sent)
});

// cost: numeric (marketing.campaigns.cost, as text/numeric from the DB). count: an engagement
// count from engagementCounts. Null when count is 0 -- division by zero is not "free".
const costPerResult = (cost, count) => (count > 0 ? round2(Number(cost) / count) : null);

// Extracts whatever engagement-shaped keys already exist on a channel-campaign's `stats` jsonb,
// without assuming any key is present. Never invents a count the table doesn't actually have.
const STATS_KEYS = ['sent', 'delivered', 'opened', 'clicked', 'failed', 'bounced'];
const statsFromJsonb = (stats) => {
  const out = {};
  for (const key of STATS_KEYS) {
    const value = stats && stats[key];
    if (typeof value === 'number') out[key] = value;
  }
  return out;
};

// deals: raw rows reachable from this campaign's touches, each { id, value } (may repeat the
// same deal many times -- one deal can be touched by several leads/contacts, or touched more than
// once by the same one). Dedupes by deal id before summing, so a deal's value is never counted
// twice toward one campaign's attributed revenue.
const attributedRevenue = (deals) => {
  const byId = new Map();
  for (const deal of deals || []) {
    if (!deal || !deal.id) continue;
    byId.set(deal.id, Number(deal.value) || 0);
  }
  let total = 0;
  for (const value of byId.values()) total += value;
  return { revenue: round2(total), deal_count: byId.size };
};

// cost: numeric. revenue: numeric (already summed via attributedRevenue). attempted: whether this
// campaign even has a utm_campaign to match touches against -- when false, there is no honest
// basis for a ratio at all, so every field is null and the note says why.
const campaignRoi = (cost, revenue, attempted) => {
  const costNum = Number(cost) || 0;
  if (!attempted) {
    return { attempted: false, attributed_revenue: null, deal_count: 0, roi_ratio: null, roi_pct: null, note: 'cost only, no attributed revenue data exists yet (campaign has no utm_campaign to match)' };
  }
  if (costNum <= 0) {
    return { attempted: true, attributed_revenue: round2(revenue), deal_count: null, roi_ratio: null, roi_pct: null, note: 'cost is 0, so a cost-based ROI ratio is undefined' };
  }
  const ratio = revenue / costNum;
  return { attempted: true, attributed_revenue: round2(revenue), deal_count: null, roi_ratio: round2(ratio), roi_pct: round2((ratio - 1) * 100), note: null };
};

// Builds one campaign's full report row: engagement counts/rates, cost-per-result, and the ROI
// block above. `sends` and `extraStats` are plain arrays/objects already scoped to this campaign
// by the caller (the route does the DB filtering; this module only computes).
const campaignReport = (campaign, { sends = [], attributedDeals = [] } = {}) => {
  const counts = engagementCounts(sends);
  const rates = engagementRates(counts);
  const cost = Number(campaign.cost) || 0;
  const attempted = Boolean(campaign.utm_campaign);
  const { revenue, deal_count } = attributedRevenue(attributedDeals);
  const roi = campaignRoi(cost, revenue, attempted);
  if (attempted) roi.deal_count = deal_count;

  return {
    id: campaign.id,
    name: campaign.name ?? null,
    channel: campaign.channel ?? null,
    status: campaign.status ?? null,
    utm_campaign: campaign.utm_campaign ?? null,
    recipients: campaign.recipients ?? 0,
    sent_at: campaign.sent_at ?? null,
    cost,
    engagement: counts,
    rates,
    cost_per_send: costPerResult(cost, counts.sent),
    cost_per_open: costPerResult(cost, counts.opened),
    cost_per_click: costPerResult(cost, counts.clicked),
    roi
  };
};

// sends: every sends row across every campaign in the report (already tenant-scoped by the
// caller). Buckets purely by the calendar date (UTC) of sent_at -- a send with no sent_at never
// contributes a day, since it was never actually sent.
const trendByDay = (sends) => {
  const byDay = new Map();
  for (const send of sends || []) {
    if (!send.sent_at) continue;
    const day = String(send.sent_at).slice(0, 10);
    if (!byDay.has(day)) byDay.set(day, { date: day, sent: 0, opened: 0, clicked: 0 });
    const bucket = byDay.get(day);
    bucket.sent += 1;
    if (send.opened_at) bucket.opened += 1;
    if (send.clicked_at) bucket.clicked += 1;
  }
  return Array.from(byDay.values()).sort((a, b) => (a.date < b.date ? -1 : a.date > b.date ? 1 : 0));
};

// campaigns: already-built campaignReport() rows. Rolls up totals and the overall ROI picture
// (only over campaigns that actually had a utm_campaign to attempt attribution on).
const summarize = (campaigns) => {
  const totals = { sent: 0, delivered: 0, opened: 0, clicked: 0, bounced: 0, unsubscribed: 0, complained: 0 };
  let totalCost = 0;
  let attributedRevenueTotal = 0;
  let campaignsWithAttribution = 0;
  for (const campaign of campaigns || []) {
    for (const key of Object.keys(totals)) totals[key] += campaign.engagement[key] || 0;
    totalCost += campaign.cost || 0;
    if (campaign.roi.attempted) {
      campaignsWithAttribution += 1;
      attributedRevenueTotal += campaign.roi.attributed_revenue || 0;
    }
  }
  return {
    campaign_count: (campaigns || []).length,
    campaigns_with_attribution: campaignsWithAttribution,
    totals,
    total_cost: round2(totalCost),
    total_attributed_revenue: campaignsWithAttribution > 0 ? round2(attributedRevenueTotal) : null,
    overall_roi_ratio: campaignsWithAttribution > 0 && totalCost > 0 ? round2(attributedRevenueTotal / totalCost) : null,
    rates: engagementRates(totals)
  };
};

module.exports = {
  engagementCounts,
  engagementRates,
  costPerResult,
  statsFromJsonb,
  attributedRevenue,
  campaignRoi,
  campaignReport,
  trendByDay,
  summarize
};
