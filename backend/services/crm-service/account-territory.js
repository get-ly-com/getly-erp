// Account hierarchy (parent/child companies with roll-ups) and sales territories.
// Accounts are the existing crm.companies rows; parent_id comes from migration 6300.
// Territories are the LIVE crm.territories / territory_rules / territory_reps tables. Authenticated users may only
// SELECT them, so every territory write goes through the existing database functions (crm.save_territory,
// crm.delete_territory, crm.rerun_territory_routing), which check the caller's role. Matching and owner
// picking (round robin, least loaded, owner, queue) stay in crm.territory_match / crm.territory_owner.
// Prefixes /account-hierarchy and /territories are not used anywhere else in this service.
const {
  checkParentLink,
  buildAccountTree,
  findNode,
  ultimateParentId,
  toSaveTerritoryPayload,
  withAliases,
  rebalanceReport
} = require('./account-territory-calc');

const PAGE = 1000;
const MAX_ROWS = 50000;
const ACCOUNT_FIELDS = 'id, name, parent_id, owner_id, industry, country, region, postcode, employees, territory_id';
const LEAD_FIELDS = 'id, owner_id, territory_id';
const RERUN_MODES = ['unassigned', 'territories'];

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
  const isId = (value) => typeof value === 'string' && UUID.test(value);

  const rpc = async (req, name, params = {}) => {
    const { data, error } = await crm(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw error;
    return data;
  };

  const loadAccounts = (req) => fetchAll(() => crm(req).from('companies')
    .select(ACCOUNT_FIELDS).eq('tenant_id', req.tenantId).order('id'));
  const loadOpenLeads = (req) => fetchAll(() => crm(req).from('leads')
    .select(LEAD_FIELDS).eq('tenant_id', req.tenantId).in('status', ['new', 'working']).order('id'));
  const loadContacts = (req) => fetchAll(() => crm(req).from('contacts')
    .select('company_id').eq('tenant_id', req.tenantId).not('company_id', 'is', null).order('id'));
  const loadDeals = async (req) => {
    const rows = await fetchAll(() => crm(req).from('deals')
      .select('id, company_id, value, stage:stages(kind)').eq('tenant_id', req.tenantId)
      .not('company_id', 'is', null).order('id'));
    return rows.map((row) => ({ company_id: row.company_id, value: row.value, stage_kind: row.stage?.kind ?? null }));
  };
  // crm.territories_overview returns territories with their rules and reps, plus counts
  const loadOverview = async (req) => {
    const data = await rpc(req, 'territories_overview');
    return { ...data, territories: (data?.territories || []).map(withAliases) };
  };
  const findTerritory = async (req, id) => {
    const overview = await loadOverview(req);
    const territory = overview.territories.find((t) => t.id === id);
    if (!territory) throw httpError(404, 'Territory not found');
    return territory;
  };

  const route = (handler) => async (req, res) => {
    try {
      await handler(req, res);
    } catch (error) {
      sendError(res, error);
    }
  };

  // ---------- account hierarchy ----------

  // GET /account-hierarchy/tree?root_id=  -> whole forest, or the tree that root_id belongs to (from its ultimate parent)
  app.get('/account-hierarchy/tree', route(async (req, res) => {
    const rootId = req.query.root_id;
    if (rootId !== undefined && !isId(rootId)) throw new Error('root_id must be an account id');
    const [accounts, deals, contacts] = await Promise.all([loadAccounts(req), loadDeals(req), loadContacts(req)]);
    const { roots, orphans, cycles } = buildAccountTree(accounts, deals, contacts);
    if (rootId === undefined) return res.json({ roots, orphans, cycles, account_count: accounts.length });
    const topId = ultimateParentId(accounts, rootId);
    if (!topId) throw httpError(404, 'Account not found');
    res.json({ roots: [findNode(roots, topId)], ultimate_parent_id: topId, orphans, cycles });
  }));

  // GET /account-hierarchy/:id -> one account's subtree with roll-ups, plus its ultimate parent
  app.get('/account-hierarchy/:id', route(async (req, res) => {
    const [accounts, deals, contacts] = await Promise.all([loadAccounts(req), loadDeals(req), loadContacts(req)]);
    const { roots } = buildAccountTree(accounts, deals, contacts);
    const node = findNode(roots, req.params.id);
    if (!node) throw httpError(404, 'Account not found');
    res.json({ ...node, ultimate_parent_id: ultimateParentId(accounts, req.params.id) });
  }));

  // PUT /account-hierarchy/:id/parent  body { parent_id: uuid | null }
  app.put('/account-hierarchy/:id/parent', route(async (req, res) => {
    const body = req.body || {};
    if (!('parent_id' in body)) throw new Error('parent_id is required (null to remove the parent)');
    const parentId = body.parent_id === '' ? null : body.parent_id;
    if (parentId !== null && !isId(parentId)) throw new Error('parent_id must be an account id');
    const accounts = await loadAccounts(req);
    const check = checkParentLink(accounts, req.params.id, parentId);
    if (!check.ok) {
      throw httpError(check.code === 'account_not_found' ? 404 : 400, check.message);
    }
    // The database trigger (crm.companies_no_cycle) checks for loops again, in case another change landed in between
    const { data, error } = await crm(req).from('companies')
      .update({ parent_id: parentId, updated_at: new Date().toISOString() })
      .eq('id', req.params.id).eq('tenant_id', req.tenantId)
      .select(ACCOUNT_FIELDS);
    if (error) throw error;
    if (!data || !data.length) throw httpError(404, 'Account not found');
    res.json(data[0]);
  }));

  // ---------- territories (static paths before /:id) ----------

  // GET /territories -> crm.territories_overview (territories with rules, reps, counts, unassigned totals)
  app.get('/territories', route(async (req, res) => {
    res.json(await loadOverview(req));
  }));

  // POST /territories/test  body { facts: { country, region, postcode, industry, employees, company_id, company_name } }
  // Preview only: which territory and owner the live rules would pick. Writes nothing.
  app.post('/territories/test', route(async (req, res) => {
    const facts = (req.body || {}).facts ?? req.body ?? {};
    if (typeof facts !== 'object' || Array.isArray(facts)) throw new Error('facts must be an object');
    res.json(await rpc(req, 'test_territory_routing', { p_facts: facts }));
  }));

  // POST /territories/assign/apply  body { mode: 'unassigned' | 'territories' }
  // Re-runs the live routing: 'unassigned' fills missing territory/owner, 'territories' re-places every open lead and account.
  app.post('/territories/assign/apply', route(async (req, res) => {
    const mode = (req.body || {}).mode ?? 'unassigned';
    if (!RERUN_MODES.includes(mode)) throw new Error(`mode must be one of ${RERUN_MODES.join(', ')}`);
    res.json(await rpc(req, 'rerun_territory_routing', { p_mode: mode }));
  }));

  // GET /territories/rebalance?include_leads=true -> accounts, leads and pipeline per territory and per record owner
  app.get('/territories/rebalance', route(async (req, res) => {
    const includeLeads = req.query.include_leads === 'true';
    const [overview, accounts, deals, leads] = await Promise.all([
      loadOverview(req), loadAccounts(req), loadDeals(req), includeLeads ? loadOpenLeads(req) : Promise.resolve([])
    ]);
    const territories = overview.territories;
    const known = new Set(territories.map((t) => t.id));
    const assignments = [
      ...accounts.filter((a) => known.has(a.territory_id))
        .map((a) => ({ record_id: a.id, kind: 'account', territory_id: a.territory_id, owner_id: a.owner_id ?? null })),
      ...leads.filter((l) => known.has(l.territory_id))
        .map((l) => ({ record_id: l.id, kind: 'lead', territory_id: l.territory_id, owner_id: l.owner_id ?? null }))
    ];
    const unassigned = accounts.filter((a) => !known.has(a.territory_id)).map((a) => a.id);
    res.json(rebalanceReport(territories, assignments, deals, unassigned));
  }));

  // POST /territories -> crm.save_territory (new)
  app.post('/territories', route(async (req, res) => {
    const payload = toSaveTerritoryPayload(req.body, null, { isId });
    const id = await rpc(req, 'save_territory', { p_territory: payload });
    res.status(201).json(await findTerritory(req, id));
  }));

  app.get('/territories/:id', route(async (req, res) => {
    res.json(await findTerritory(req, req.params.id));
  }));

  // PUT /territories/:id -> merges with the saved territory, then crm.save_territory (it rewrites rules and reps)
  app.put('/territories/:id', route(async (req, res) => {
    const existing = await findTerritory(req, req.params.id);
    const payload = toSaveTerritoryPayload(req.body, existing, { isId });
    const id = await rpc(req, 'save_territory', { p_territory: payload });
    res.json(await findTerritory(req, id));
  }));

  // DELETE /territories/:id -> crm.delete_territory (moves sub-territories up, clears territory on records)
  app.delete('/territories/:id', route(async (req, res) => {
    res.json(await rpc(req, 'delete_territory', { p_id: req.params.id }));
  }));
};
