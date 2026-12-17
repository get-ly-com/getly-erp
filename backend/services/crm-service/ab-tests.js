// A/B testing on a campaign's subject/preheader/blocks (marketing.ab_tests, previously live but
// completely orphaned -- no backend code read or wrote it before this file). One row per
// campaign: campaign_id is the table's primary key and FK to marketing.campaigns(id) ON DELETE
// CASCADE, so "attach a test" is an upsert, not a plain insert.
//
// Deterministic only. There is no scheduler here: /start and /winner are called by whoever (a
// person, or a future cron) decides it is time, using the wait_hours/test_percent the test
// itself stores. This file does not pick a winner on its own and does not send anything.
const { createFields, updateFields, startFields, winnerFields } = require('./ab-tests-fields');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const httpError = (status, message) => Object.assign(new Error(message), { status });

module.exports = function register(app, { sendError }) {
  const abTests = (req) => req.db.schema('marketing').from('ab_tests');

  const route = (handler) => async (req, res) => {
    try {
      await handler(req, res);
    } catch (error) {
      sendError(res, error);
    }
  };

  const requireCampaignId = (req) => {
    const id = req.params.campaignId;
    if (!UUID.test(id)) throw httpError(404, 'Test not found');
    return id;
  };

  const loadOne = async (req, campaignId) => {
    const { data, error } = await abTests(req).select('*').eq('campaign_id', campaignId).eq('tenant_id', req.tenantId).maybeSingle();
    if (error) throw error;
    if (!data) throw httpError(404, 'Test not found');
    return data;
  };

  // GET /ab-tests -> every test for the tenant, most recently updated first
  app.get('/ab-tests', route(async (req, res) => {
    const { data, error } = await abTests(req).select('*').eq('tenant_id', req.tenantId).order('updated_at', { ascending: false });
    if (error) throw error;
    res.json(data || []);
  }));

  // GET /ab-tests/:campaignId -> the one test attached to that campaign
  app.get('/ab-tests/:campaignId', route(async (req, res) => {
    res.json(await loadOne(req, requireCampaignId(req)));
  }));

  // POST /ab-tests body: { campaign_id, subject_b?, preheader_b?, blocks_b?, test_percent?,
  // wait_hours?, metric?, enabled? } -> attaches (or re-attaches) a test to that campaign.
  // Upsert on the primary key so calling this twice on the same campaign just updates settings
  // instead of erroring.
  app.post('/ab-tests', route(async (req, res) => {
    const fields = createFields(req.body || {});
    const { data, error } = await abTests(req)
      .upsert({ tenant_id: req.tenantId, ...fields }, { onConflict: 'campaign_id' })
      .select('*');
    if (error) throw error;
    res.status(201).json(data[0]);
  }));

  // PUT /ab-tests/:campaignId -> patches variant-B content and test settings only; lifecycle
  // (stage/winner) is owned by the actions below, not by a free-form PUT.
  app.put('/ab-tests/:campaignId', route(async (req, res) => {
    const campaignId = requireCampaignId(req);
    const fields = updateFields(req.body || {});
    const { data, error } = await abTests(req).update(fields).eq('campaign_id', campaignId).eq('tenant_id', req.tenantId).select('*');
    if (error) throw error;
    if (!data.length) throw httpError(404, 'Test not found');
    res.json(data[0]);
  }));

  // POST /ab-tests/:campaignId/start -> moves a 'ready' test into its waiting window.
  app.post('/ab-tests/:campaignId/start', route(async (req, res) => {
    const campaignId = requireCampaignId(req);
    const current = await loadOne(req, campaignId);
    if (current.stage !== 'ready') throw httpError(409, 'Only a ready test can be started');
    const { data, error } = await abTests(req)
      .update(startFields(current.wait_hours))
      .eq('campaign_id', campaignId)
      .eq('tenant_id', req.tenantId)
      .select('*');
    if (error) throw error;
    res.json(data[0]);
  }));

  // POST /ab-tests/:campaignId/winner body: { winner: 'a'|'b', result? } -> records the call and
  // closes the test out. `result` is stored exactly as sent; nothing here computes it.
  app.post('/ab-tests/:campaignId/winner', route(async (req, res) => {
    const campaignId = requireCampaignId(req);
    const current = await loadOne(req, campaignId);
    if (current.stage === 'done') throw httpError(409, 'This test already has a winner');
    const { data, error } = await abTests(req)
      .update(winnerFields(req.body || {}))
      .eq('campaign_id', campaignId)
      .eq('tenant_id', req.tenantId)
      .select('*');
    if (error) throw error;
    res.json(data[0]);
  }));

  // DELETE /ab-tests/:campaignId -> detaches the test from the campaign
  app.delete('/ab-tests/:campaignId', route(async (req, res) => {
    const campaignId = requireCampaignId(req);
    const { data, error } = await abTests(req).delete().eq('campaign_id', campaignId).eq('tenant_id', req.tenantId).select('campaign_id');
    if (error) throw error;
    if (!data.length) throw httpError(404, 'Test not found');
    res.json({ success: true });
  }));
};
