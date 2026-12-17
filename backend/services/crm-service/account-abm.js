// Gap register category 25:
//   - Influence mapping (HIGH): for a deal, who are the stakeholders, what role do they play
//     (champion/decision_maker/blocker/influencer/user) and how much do they support the deal
//     (a 1-5 scale the rep sets themselves -- no AI-inferred score). crm.deal_stakeholders,
//     new in migration 6432.
//   - Account-based marketing (MEDIUM): target a campaign at a curated, named list of accounts
//     rather than a generic contact list, and see engagement per account across its contacts.
//
// Live-database findings checked before writing anything here (read-only execute_sql against
// tgnlwebvbuppafytztym; no DDL run):
//   - crm.abm_lists and crm.abm_list_accounts already exist live (name/goal, and company_id +
//     tier 'tier_1'/'tier_2'/'tier_3' per account) -- a prior wave built exactly the "named
//     curated account list" shape this gap asks for, but it shipped with only a SELECT policy
//     (abm_lists_read / abm_accounts_read) and zero backend code referencing it anywhere
//     (`grep -ril abm backend/services` returned nothing before this file). Nothing could ever
//     create or edit a list through the app. Migration 6432 adds the missing write policy;
//     this file is the first code to read or write these tables.
//   - crm.account_plan_stakeholders already exists live too, but it is scoped to an account
//     *plan* (crm.account_plans.company_id), not to a deal/opportunity -- it answers "who
//     matters for this account relationship", not "who is driving (or blocking) this specific
//     deal", which is what the gap register item actually asks for. It is left exactly as is;
//     crm.deal_stakeholders here is a new, deal-scoped table, deliberately mirroring its
//     role vocabulary (decision_maker/influencer/champion/blocker/user) for consistency.
//   - marketing.campaigns.list_ids (uuid[]) points at marketing.lists, a generic contact list --
//     there was no account-level targeting concept anywhere in the schema before this. Rather
//     than add new generic-list machinery, campaigns gets one nullable abm_list_id column
//     (migration 6432) linking it to a crm.abm_lists row: "target this named list of accounts"
//     is now literally one field on the campaign, no new join table needed.
//   - Engagement rollup reads marketing.sends (opened_at/clicked_at/opens/clicks already live
//     columns) for the one campaign being looked at, and crm.contacts for company membership.
//     All the counting happens in account-abm-calc.js (buildAccountEngagementRollup), not in a
//     database function, matching the fetch-then-calculate-in-JS pattern already used by
//     win-loss.js / account-territory.js in this service. No AI/ML: a contact "engaged" only
//     when a send row already has a recorded open or click signal.
//
// Prefixes /deals/:id/stakeholders, /stakeholders, /abm-lists are not used anywhere else in
// this service. /marketing/campaigns/:id/abm-list reuses the existing campaign row (no new
// marketing route file).
const {
  STAKEHOLDER_ROLES,
  stakeholderCreateFields,
  stakeholderUpdateFields,
  abmListCreateFields,
  abmListUpdateFields,
  abmAccountFields,
  abmAccountTierFields,
  parseAbmListId,
  buildAccountEngagementRollup
} = require('./account-abm-calc');

const PAGE = 1000;
const MAX_ROWS = 50000;
const STAKEHOLDER_FIELDS = '*, contact:contacts(id, name, job_title, email)';
const ABM_LIST_FIELDS = '*, accounts:abm_list_accounts(company_id, tier, added_at, company:companies(id, name))';

const httpError = (status, message) => Object.assign(new Error(message), { status });

// Reads every row for the tenant in pages (PostgREST caps a single read)
const fetchAll = async (build) => {
  const rows = [];
  for (let from = 0; ; from += PAGE) {
    const { data, error } = await build().range(from, from + PAGE - 1);
    if (error) throw error;
    rows.push(...(data || []));
    if (!data || data.length < PAGE) return rows;
    if (rows.length >= MAX_ROWS) throw httpError(422, `More than ${MAX_ROWS} rows; narrow the request`);
  }
};

module.exports = function register(app, { sendError, UUID }) {
  const crm = (req) => req.db.schema('crm');
  const marketing = (req) => req.db.schema('marketing');
  const isId = (value) => typeof value === 'string' && UUID.test(value);

  const route = (handler) => async (req, res) => {
    try {
      await handler(req, res);
    } catch (error) {
      sendError(res, error);
    }
  };

  const requireDeal = async (req, id) => {
    const { data, error } = await crm(req).from('deals').select('id').eq('id', id).eq('tenant_id', req.tenantId).maybeSingle();
    if (error) throw error;
    if (!data) throw httpError(404, 'Deal not found');
  };

  const requireAbmList = async (req, id) => {
    const { data, error } = await crm(req).from('abm_lists').select('id').eq('id', id).eq('tenant_id', req.tenantId).maybeSingle();
    if (error) throw error;
    if (!data) throw httpError(404, 'Account list not found');
  };

  // ---------- Influence mapping: crm.deal_stakeholders ----------

  // GET /deals/:id/stakeholders -> every stakeholder mapped for this deal
  app.get('/deals/:id/stakeholders', route(async (req, res) => {
    await requireDeal(req, req.params.id);
    const { data, error } = await crm(req).from('deal_stakeholders')
      .select(STAKEHOLDER_FIELDS)
      .eq('deal_id', req.params.id)
      .eq('tenant_id', req.tenantId)
      .order('created_at', { ascending: true });
    if (error) throw error;
    res.json(data || []);
  }));

  // POST /deals/:id/stakeholders  body { contact_id, role?, support_level?, notes? }
  app.post('/deals/:id/stakeholders', route(async (req, res) => {
    await requireDeal(req, req.params.id);
    const fields = stakeholderCreateFields(req.body || {});
    const { data, error } = await crm(req).from('deal_stakeholders')
      .insert([{ tenant_id: req.tenantId, deal_id: req.params.id, ...fields }])
      .select(STAKEHOLDER_FIELDS);
    if (error) throw error;
    res.status(201).json(data[0]);
  }));

  // PUT /stakeholders/:id  body { role?, support_level?, notes? } -- contact_id/deal_id are set once, on create
  app.put('/stakeholders/:id', route(async (req, res) => {
    const fields = stakeholderUpdateFields(req.body || {});
    const { data, error } = await crm(req).from('deal_stakeholders')
      .update({ ...fields, updated_at: new Date().toISOString() })
      .eq('id', req.params.id)
      .eq('tenant_id', req.tenantId)
      .select(STAKEHOLDER_FIELDS);
    if (error) throw error;
    if (!data.length) return res.status(404).json({ error: 'Stakeholder not found' });
    res.json(data[0]);
  }));

  // DELETE /stakeholders/:id
  app.delete('/stakeholders/:id', route(async (req, res) => {
    const { data, error } = await crm(req).from('deal_stakeholders')
      .delete()
      .eq('id', req.params.id)
      .eq('tenant_id', req.tenantId)
      .select('id');
    if (error) throw error;
    if (!data.length) return res.status(404).json({ error: 'Stakeholder not found' });
    res.json({ success: true });
  }));

  // What a rep may choose, for the stakeholder form
  app.get('/stakeholders/roles', route(async (req, res) => {
    res.json(STAKEHOLDER_ROLES);
  }));

  // ---------- Account-based marketing: crm.abm_lists / abm_list_accounts ----------

  // GET /abm-lists -> every named account list for the tenant, with its accounts
  app.get('/abm-lists', route(async (req, res) => {
    const { data, error } = await crm(req).from('abm_lists')
      .select(ABM_LIST_FIELDS)
      .eq('tenant_id', req.tenantId)
      .order('created_at', { ascending: false });
    if (error) throw error;
    res.json(data || []);
  }));

  app.get('/abm-lists/:id', route(async (req, res) => {
    const { data, error } = await crm(req).from('abm_lists')
      .select(ABM_LIST_FIELDS)
      .eq('id', req.params.id)
      .eq('tenant_id', req.tenantId)
      .maybeSingle();
    if (error) throw error;
    if (!data) return res.status(404).json({ error: 'Account list not found' });
    res.json(data);
  }));

  // POST /abm-lists  body { name, goal? }
  app.post('/abm-lists', route(async (req, res) => {
    const fields = abmListCreateFields(req.body || {});
    const { data, error } = await crm(req).from('abm_lists')
      .insert([{ tenant_id: req.tenantId, ...fields }])
      .select(ABM_LIST_FIELDS);
    if (error) throw error;
    res.status(201).json(data[0]);
  }));

  app.put('/abm-lists/:id', route(async (req, res) => {
    const fields = abmListUpdateFields(req.body || {});
    const { data, error } = await crm(req).from('abm_lists')
      .update(fields)
      .eq('id', req.params.id)
      .eq('tenant_id', req.tenantId)
      .select(ABM_LIST_FIELDS);
    if (error) throw error;
    if (!data.length) return res.status(404).json({ error: 'Account list not found' });
    res.json(data[0]);
  }));

  app.delete('/abm-lists/:id', route(async (req, res) => {
    const { data, error } = await crm(req).from('abm_lists')
      .delete()
      .eq('id', req.params.id)
      .eq('tenant_id', req.tenantId)
      .select('id');
    if (error) throw error;
    if (!data.length) return res.status(404).json({ error: 'Account list not found' });
    res.json({ success: true });
  }));

  // POST /abm-lists/:id/accounts  body { company_id, tier? } -- adds (or re-tiers) one account
  app.post('/abm-lists/:id/accounts', route(async (req, res) => {
    await requireAbmList(req, req.params.id);
    const fields = abmAccountFields(req.body || {});
    const { data, error } = await crm(req).from('abm_list_accounts')
      .upsert([{ tenant_id: req.tenantId, list_id: req.params.id, ...fields }], { onConflict: 'list_id,company_id' })
      .select('*, company:companies(id, name)');
    if (error) throw error;
    res.status(201).json(data[0]);
  }));

  // PUT /abm-lists/:id/accounts/:companyId  body { tier }
  app.put('/abm-lists/:id/accounts/:companyId', route(async (req, res) => {
    if (!isId(req.params.companyId)) throw httpError(404, 'Account not found');
    const fields = abmAccountTierFields(req.body || {});
    const { data, error } = await crm(req).from('abm_list_accounts')
      .update(fields)
      .eq('list_id', req.params.id)
      .eq('company_id', req.params.companyId)
      .eq('tenant_id', req.tenantId)
      .select('*, company:companies(id, name)');
    if (error) throw error;
    if (!data.length) return res.status(404).json({ error: 'Account not found on that list' });
    res.json(data[0]);
  }));

  // DELETE /abm-lists/:id/accounts/:companyId
  app.delete('/abm-lists/:id/accounts/:companyId', route(async (req, res) => {
    if (!isId(req.params.companyId)) throw httpError(404, 'Account not found');
    const { data, error } = await crm(req).from('abm_list_accounts')
      .delete()
      .eq('list_id', req.params.id)
      .eq('company_id', req.params.companyId)
      .eq('tenant_id', req.tenantId)
      .select('company_id');
    if (error) throw error;
    if (!data.length) return res.status(404).json({ error: 'Account not found on that list' });
    res.json({ success: true });
  }));

  // PUT /marketing/campaigns/:id/abm-list  body { abm_list_id: uuid | null } -- "target this named account list"
  app.put('/marketing/campaigns/:id/abm-list', route(async (req, res) => {
    const abmListId = parseAbmListId(req.body ? req.body.abm_list_id : undefined);
    if (abmListId) await requireAbmList(req, abmListId);
    const { data, error } = await marketing(req).from('campaigns')
      .update({ abm_list_id: abmListId, updated_at: new Date().toISOString() })
      .eq('id', req.params.id)
      .eq('tenant_id', req.tenantId)
      .select('*');
    if (error) throw error;
    if (!data.length) return res.status(404).json({ error: 'Campaign not found' });
    res.json(data[0]);
  }));

  // GET /abm-lists/:id/engagement?campaign_id=  -> per-account contact/sent/engaged counts for one campaign
  app.get('/abm-lists/:id/engagement', route(async (req, res) => {
    await requireAbmList(req, req.params.id);
    const campaignId = req.query.campaign_id;
    if (!isId(campaignId)) throw new Error('campaign_id is required');

    const { data: accountRows, error: accountsError } = await crm(req).from('abm_list_accounts')
      .select('company_id, tier, company:companies(id, name)')
      .eq('list_id', req.params.id)
      .eq('tenant_id', req.tenantId);
    if (accountsError) throw accountsError;
    const accounts = (accountRows || []).map((row) => ({
      company_id: row.company_id, company_name: row.company?.name ?? null, tier: row.tier
    }));
    if (!accounts.length) return res.json([]);

    const companyIds = accounts.map((a) => a.company_id);
    const contacts = await fetchAll(() => crm(req).from('contacts')
      .select('id, company_id').eq('tenant_id', req.tenantId).in('company_id', companyIds));
    const sends = await fetchAll(() => marketing(req).from('sends')
      .select('contact_id, opened_at, clicked_at, opens, clicks')
      .eq('tenant_id', req.tenantId).eq('campaign_id', campaignId).not('contact_id', 'is', null));

    res.json(buildAccountEngagementRollup(accounts, contacts, sends));
  }));
};
