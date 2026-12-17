// Marketing campaigns and journeys: basic CRUD + journey activate/pause.
//
// Scope note (wave 12, build/g12-marketing-core). A prior closing-audit wave found the whole
// `marketing` schema live in the database with real columns (and RLS enabled, but with only
// SELECT policies -- no table in the schema could be written to through the app at all) and
// ZERO backend code referencing it anywhere. This file wires in the two most foundational
// pieces, marketing.campaigns and marketing.journeys, and deliberately does NOT:
//   - send or dispatch anything (no email/SMS/push/WhatsApp integration). A campaign or
//     journey can be created, edited, listed and "activated", but nothing here ever contacts
//     a provider -- that is a separate, external-integration-dependent task.
//   - touch marketing.ab_tests or the per-channel tables (mms/sms/push/wa_campaigns) -- a
//     sibling wave-12 agent owns A/B testing + multi-channel campaign tables.
//   - touch marketing analytics/attribution tables -- another sibling wave-12 agent owns those.
//   - run a step-execution runner against marketing.journey_runs / marketing.journey_steps.
//     Those turned out to be a per-contact run-state table and a per-run outcome log (not a
//     step-definition table -- the journey definition itself lives in journeys.steps/graph),
//     and a runner that actually advances contacts through steps is explicitly out of scope.
//   - use any AI/ML personalization, even where a column name (e.g. campaigns.audience) might
//     suggest it. Audience here is stored as-is, never computed.
//
// Every route below runs as the signed-in user (req.db: the anon-key client carrying the
// user's own JWT, same as every other crm-service route), so marketing's row-level security
// decides who can read or write what. See migration
// 6420_marketing_campaigns_journeys_write_rls.sql for the write policy this depends on -- it
// must be applied before these write routes will succeed against the live database.
const {
  CAMPAIGN_CHANNELS,
  campaignCreateFields,
  campaignUpdateFields,
  journeyCreateFields,
  journeyUpdateFields
} = require('./marketing-fields');

const CAMPAIGN_FIELDS = '*';
const JOURNEY_FIELDS = '*';

module.exports = function register(app, { sendError }) {
  const marketing = (req) => req.db.schema('marketing');
  const campaigns = (req) => marketing(req).from('campaigns');
  const journeys = (req) => marketing(req).from('journeys');

  // ---- Campaigns ----

  app.get('/marketing/campaigns', async (req, res) => {
    try {
      let query = campaigns(req).select(CAMPAIGN_FIELDS).eq('tenant_id', req.tenantId).order('created_at', { ascending: false });
      if (req.query.channel !== undefined) {
        if (!CAMPAIGN_CHANNELS.includes(req.query.channel)) throw new Error(`Choose a channel: ${CAMPAIGN_CHANNELS.join(', ')}`);
        query = query.eq('channel', req.query.channel);
      }
      if (req.query.status !== undefined) query = query.eq('status', req.query.status);
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/marketing/campaigns/:id', async (req, res) => {
    try {
      const { data, error } = await campaigns(req)
        .select(CAMPAIGN_FIELDS)
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (error) throw error;
      if (!data) return res.status(404).json({ error: 'Campaign not found' });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/marketing/campaigns', async (req, res) => {
    try {
      const fields = campaignCreateFields(req.body || {});
      const { data, error } = await campaigns(req)
        .insert([{ tenant_id: req.tenantId, status: 'draft', ...fields }])
        .select(CAMPAIGN_FIELDS);
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // A campaign can be edited any time before it is archived; nothing here ever sends it, so
  // there is no "already sending" state to protect against.
  app.put('/marketing/campaigns/:id', async (req, res) => {
    try {
      const fields = campaignUpdateFields(req.body || {});
      const { data, error } = await campaigns(req)
        .update({ ...fields, updated_at: new Date().toISOString() })
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .neq('status', 'archived')
        .select(CAMPAIGN_FIELDS);
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Campaign not found, or it is archived' });
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/marketing/campaigns/:id/archive', async (req, res) => {
    try {
      const { data, error } = await campaigns(req)
        .update({ status: 'archived', updated_at: new Date().toISOString() })
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .select(CAMPAIGN_FIELDS);
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Campaign not found' });
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Journeys ----

  app.get('/marketing/journeys', async (req, res) => {
    try {
      let query = journeys(req).select(JOURNEY_FIELDS).eq('tenant_id', req.tenantId).order('created_at', { ascending: false });
      if (req.query.status !== undefined) query = query.eq('status', req.query.status);
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/marketing/journeys/:id', async (req, res) => {
    try {
      const { data, error } = await journeys(req)
        .select(JOURNEY_FIELDS)
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (error) throw error;
      if (!data) return res.status(404).json({ error: 'Journey not found' });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/marketing/journeys', async (req, res) => {
    try {
      const fields = journeyCreateFields(req.body || {});
      const { data, error } = await journeys(req)
        .insert([{ tenant_id: req.tenantId, status: 'draft', ...fields }])
        .select(JOURNEY_FIELDS);
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // A journey's steps/graph can only change while it is a draft -- once active, contacts may
  // already be mid-step against the old shape (tracked in journey_runs, which this wave does
  // not touch).
  app.put('/marketing/journeys/:id', async (req, res) => {
    try {
      const fields = journeyUpdateFields(req.body || {});
      const { data, error } = await journeys(req)
        .update({ ...fields, updated_at: new Date().toISOString() })
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .eq('status', 'draft')
        .select(JOURNEY_FIELDS);
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Journey not found, or it is not a draft' });
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Activating/pausing only ever change status (and started_at, set once). Neither one
  // enrolls a contact, runs a step, or sends anything.
  app.post('/marketing/journeys/:id/activate', async (req, res) => {
    try {
      const existing = await journeys(req)
        .select('status, started_at')
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (existing.error) throw existing.error;
      if (!existing.data) return res.status(404).json({ error: 'Journey not found' });
      if (!['draft', 'paused'].includes(existing.data.status)) {
        return res.status(409).json({ error: 'Only a draft or paused journey can be activated' });
      }
      const update = { status: 'active', updated_at: new Date().toISOString() };
      if (!existing.data.started_at) update.started_at = new Date().toISOString();
      const { data, error } = await journeys(req)
        .update(update)
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .select(JOURNEY_FIELDS);
      if (error) throw error;
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/marketing/journeys/:id/pause', async (req, res) => {
    try {
      const existing = await journeys(req)
        .select('status')
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (existing.error) throw existing.error;
      if (!existing.data) return res.status(404).json({ error: 'Journey not found' });
      if (existing.data.status !== 'active') {
        return res.status(409).json({ error: 'Only an active journey can be paused' });
      }
      const { data, error } = await journeys(req)
        .update({ status: 'paused', updated_at: new Date().toISOString() })
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .select(JOURNEY_FIELDS);
      if (error) throw error;
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });
};
