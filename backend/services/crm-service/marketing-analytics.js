// Read-only marketing analytics: engagement rollup + campaign ROI over data that already
// exists. See marketing-analytics-calc.js for the full scope note on what is and isn't real on
// the live database (engagement comes from marketing.sends, attribution from marketing.touches).
//
// No new RLS is needed and no migration ships with this route: every table read below
// (marketing.campaigns/sends/touches/spend, crm.leads/deals) already has a SELECT policy the
// signed-in user's own JWT satisfies (RLS on marketing.sends/touches/spend was already enabled
// with a working `access_view` SELECT policy before this wave -- the gap was that nothing in the
// backend ever queried them, not that they were unreadable). This file only reads; it never
// writes to any of these tables.
const { campaignReport, trendByDay, summarize } = require('./marketing-analytics-calc');

const PAGE = 1000;
const MAX_ROWS = 20000;

const httpError = (status, message) => Object.assign(new Error(message), { status });

const fetchAll = async (build) => {
  const rows = [];
  for (let from = 0; ; from += PAGE) {
    const { data, error } = await build().range(from, from + PAGE - 1);
    if (error) throw error;
    rows.push(...(data || []));
    if (!data || data.length < PAGE) return rows;
    if (rows.length >= MAX_ROWS) throw httpError(422, `More than ${MAX_ROWS} rows; narrow the request with ?channel or ?since`);
  }
};

const uniq = (values) => Array.from(new Set((values || []).filter((v) => v != null)));

module.exports = function register(app, { sendError }) {
  const marketing = (req) => req.db.schema('marketing');
  const crm = (req) => req.db.schema('crm');

  const route = (handler) => async (req, res) => {
    try {
      await handler(req, res);
    } catch (error) {
      sendError(res, error);
    }
  };

  const loadCampaigns = async (req) => {
    let query = marketing(req).from('campaigns')
      .select('id, name, channel, status, utm_campaign, recipients, cost, sent_at')
      .eq('tenant_id', req.tenantId)
      .order('created_at', { ascending: false });
    if (req.query.channel !== undefined) query = query.eq('channel', req.query.channel);
    if (req.query.since !== undefined) query = query.gte('sent_at', req.query.since);
    return fetchAll(() => query);
  };

  const loadSends = async (req, campaignIds) => {
    if (!campaignIds.length) return [];
    return fetchAll(() => marketing(req).from('sends')
      .select('campaign_id, sent_at, delivered_at, opened_at, clicked_at, bounced_at, unsubscribed_at, complained_at, lead_id, contact_id')
      .eq('tenant_id', req.tenantId)
      .in('campaign_id', campaignIds)
      .order('id'));
  };

  // Attribution basis: touches whose utm_campaign matches one of this tenant's campaigns' own
  // utm_campaign (campaign_id on touches is a real FK but is populated on only a small minority
  // of live rows, so utm_campaign free-text matching is the one that actually finds anything).
  const loadTouches = async (req, utmCampaigns) => {
    if (!utmCampaigns.length) return [];
    return fetchAll(() => marketing(req).from('touches')
      .select('utm_campaign, campaign_id, lead_id, contact_id')
      .eq('tenant_id', req.tenantId)
      .in('utm_campaign', utmCampaigns));
  };

  // lead_id -> crm.leads.converted_deal_id -> a won/open/lost deal, only once that lead has
  // actually converted. A lead that never converted contributes nothing -- that is not a bug, it
  // is the honest state of "no revenue yet".
  const loadDealsViaLeads = async (req, leadIds) => {
    if (!leadIds.length) return [];
    const leads = await fetchAll(() => crm(req).from('leads')
      .select('id, converted_deal_id')
      .eq('tenant_id', req.tenantId)
      .in('id', leadIds));
    const dealIds = uniq(leads.map((lead) => lead.converted_deal_id));
    if (!dealIds.length) return [];
    const deals = await fetchAll(() => crm(req).from('deals')
      .select('id, value, contact_id')
      .eq('tenant_id', req.tenantId)
      .in('id', dealIds));
    return leads
      .filter((lead) => lead.converted_deal_id)
      .map((lead) => ({ lead_id: lead.id, deal: deals.find((deal) => deal.id === lead.converted_deal_id) }))
      .filter((row) => row.deal);
  };

  // contact_id -> every deal filed directly against that contact (crm.deals.contact_id). A deal
  // still open counts too -- attributed revenue is pipeline the campaign can be credited for
  // reaching, not only revenue already banked. (ROI math still only uses deal.value, same as a
  // won deal, since crm.deals has no separate "recognized revenue" column.)
  const loadDealsViaContacts = async (req, contactIds) => {
    if (!contactIds.length) return [];
    return fetchAll(() => crm(req).from('deals')
      .select('id, value, contact_id')
      .eq('tenant_id', req.tenantId)
      .in('contact_id', contactIds));
  };

  const buildReport = async (req) => {
    const campaigns = await loadCampaigns(req);
    const campaignIds = campaigns.map((c) => c.id);
    const utmCampaigns = uniq(campaigns.map((c) => c.utm_campaign));

    const [sends, touches] = await Promise.all([
      loadSends(req, campaignIds),
      loadTouches(req, utmCampaigns)
    ]);

    const leadIds = uniq(touches.map((t) => t.lead_id));
    const contactIds = uniq(touches.map((t) => t.contact_id));
    const [dealsViaLeads, dealsViaContacts] = await Promise.all([
      loadDealsViaLeads(req, leadIds),
      loadDealsViaContacts(req, contactIds)
    ]);

    const dealsByContact = new Map();
    for (const deal of dealsViaContacts) {
      if (!deal.contact_id) continue;
      if (!dealsByContact.has(deal.contact_id)) dealsByContact.set(deal.contact_id, []);
      dealsByContact.get(deal.contact_id).push(deal);
    }
    const dealByLead = new Map(dealsViaLeads.map((row) => [row.lead_id, row.deal]));

    const sendsByCampaign = new Map();
    for (const send of sends) {
      if (!send.campaign_id) continue;
      if (!sendsByCampaign.has(send.campaign_id)) sendsByCampaign.set(send.campaign_id, []);
      sendsByCampaign.get(send.campaign_id).push(send);
    }

    const dealsByUtm = new Map();
    for (const touch of touches) {
      if (!touch.utm_campaign) continue;
      const found = [];
      if (touch.lead_id && dealByLead.has(touch.lead_id)) found.push(dealByLead.get(touch.lead_id));
      if (touch.contact_id && dealsByContact.has(touch.contact_id)) found.push(...dealsByContact.get(touch.contact_id));
      if (!found.length) continue;
      if (!dealsByUtm.has(touch.utm_campaign)) dealsByUtm.set(touch.utm_campaign, []);
      dealsByUtm.get(touch.utm_campaign).push(...found);
    }

    const campaignRows = campaigns.map((campaign) => campaignReport(campaign, {
      sends: sendsByCampaign.get(campaign.id) || [],
      attributedDeals: campaign.utm_campaign ? (dealsByUtm.get(campaign.utm_campaign) || []) : []
    }));

    return {
      generated_at: new Date().toISOString(),
      campaigns: campaignRows,
      trend: trendByDay(sends),
      summary: summarize(campaignRows),
      notes: [
        'Engagement counts come from marketing.sends (per-recipient), not marketing.campaigns itself.',
        'ROI attribution matches a campaign\'s utm_campaign against marketing.touches.utm_campaign, then follows that touch\'s lead_id (via crm.leads.converted_deal_id) or contact_id (via crm.deals.contact_id) to a real deal value. A campaign with no utm_campaign is reported as cost-only.',
        'Attribution is free-text matched and can be multi-touch: the same deal can appear under more than one campaign if more than one campaign\'s touches reached it.'
      ]
    };
  };

  // GET /marketing/analytics -> the full live report. Optional ?channel=email and
  // ?since=YYYY-MM-DD narrow which campaigns are included (and therefore which sends/touches are
  // pulled in behind them).
  app.get('/marketing/analytics', route(async (req, res) => {
    res.json(await buildReport(req));
  }));
};
