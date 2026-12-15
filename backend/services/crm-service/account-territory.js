// Account hierarchy (parent/child companies with roll-ups) and sales territories (rules, assignment, rebalance).
// Accounts are the existing crm.companies rows. Every query is filtered by req.tenantId.
// Prefixes /account-hierarchy and /territories are new, so nothing here clashes with /companies/:id in server.js.
const {
  checkParentLink,
  buildAccountTree,
  findNode,
  ultimateParentId,
  parseTerritory,
  assignTerritories,
  rebalanceReport
} = require('./account-territory-calc');

const PAGE = 1000;
const MAX_ROWS = 50000;
const UPDATE_CHUNK = 200;
const ACCOUNT_FIELDS = 'id, name, parent_id, owner_id, industry, country, region, postcode, employee_count, territory_id';
const LEAD_FIELDS = 'id, name, owner_id, industry, country, region, postcode, employee_count, territory_id, status';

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

const chunks = (list, size) => {
  const out = [];
  for (let i = 0; i < list.length; i += size) out.push(list.slice(i, i + size));
  return out;
};

module.exports = function register(app, { sendError, UUID }) {
  const crm = (req) => req.db.schema('crm');
  const isId = (value) => typeof value === 'string' && UUID.test(value);

  const loadAccounts = (req) => fetchAll(() => crm(req).from('companies')
    .select(ACCOUNT_FIELDS).eq('tenant_id', req.tenantId).order('id'));
  const loadLeads = (req) => fetchAll(() => crm(req).from('leads')
    .select(LEAD_FIELDS).eq('tenant_id', req.tenantId).neq('status', 'converted').order('id'));
  const loadContacts = (req) => fetchAll(() => crm(req).from('contacts')
    .select('company_id').eq('tenant_id', req.tenantId).not('company_id', 'is', null).order('id'));
  const loadDeals = async (req) => {
    const rows = await fetchAll(() => crm(req).from('deals')
      .select('id, company_id, value, stage:stages(kind)').eq('tenant_id', req.tenantId)
      .not('company_id', 'is', null).order('id'));
    return rows.map((row) => ({ company_id: row.company_id, value: row.value, stage_kind: row.stage?.kind ?? null }));
  };
  const loadTerritories = (req) => fetchAll(() => crm(req).from('territories')
    .select('*').eq('tenant_id', req.tenantId).order('priority').order('name').order('id'));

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
    // The database trigger checks for loops again, in case another change landed in between
    const { data, error } = await crm(req).from('companies')
      .update({ parent_id: parentId, updated_at: new Date().toISOString() })
      .eq('id', req.params.id).eq('tenant_id', req.tenantId)
      .select(ACCOUNT_FIELDS);
    if (error) throw error;
    if (!data || !data.length) throw httpError(404, 'Account not found');
    res.json(data[0]);
  }));

  // ---------- territories (static paths before /:id) ----------

  app.get('/territories', route(async (req, res) => {
    res.json(await loadTerritories(req));
  }));

  // POST /territories/assign  body { include_leads?: boolean } -> preview only, writes nothing
  app.post('/territories/assign', route(async (req, res) => {
    const includeLeads = (req.body || {}).include_leads === true;
    const [territories, accounts, leads] = await Promise.all([
      loadTerritories(req), loadAccounts(req), includeLeads ? loadLeads(req) : Promise.resolve([])
    ]);
    const records = [
      ...accounts.map((a) => ({ ...a, kind: 'account' })),
      ...leads.map((l) => ({ ...l, kind: 'lead' }))
    ];
    const result = assignTerritories(territories, records);
    const current = new Map(records.map((r) => [`${r.kind}:${r.id}`, r.territory_id ?? null]));
    const changes = result.matched.filter((m) => current.get(`${m.kind}:${m.record_id}`) !== m.territory_id).length;
    res.json({ ...result, territory_count: territories.length, record_count: records.length, changes });
  }));

  // POST /territories/assign/apply  body { include_leads?: boolean, set_owner?: boolean, clear_unmatched?: boolean }
  // Saves territory_id on matched accounts (and leads). Owner is only changed when set_owner is true.
  app.post('/territories/assign/apply', route(async (req, res) => {
    const body = req.body || {};
    for (const flag of ['include_leads', 'set_owner', 'clear_unmatched']) {
      if (body[flag] !== undefined && typeof body[flag] !== 'boolean') throw new Error(`${flag} must be true or false`);
    }
    const [territories, accounts, leads] = await Promise.all([
      loadTerritories(req), loadAccounts(req), body.include_leads ? loadLeads(req) : Promise.resolve([])
    ]);
    const records = [...accounts.map((a) => ({ ...a, kind: 'account' })), ...leads.map((l) => ({ ...l, kind: 'lead' }))];
    const byKey = new Map(records.map((r) => [`${r.kind}:${r.id}`, r]));
    const { matched, unmatched } = assignTerritories(territories, records);

    // Group identical updates so each group is one write
    const groups = new Map();
    const addToGroup = (kind, territoryId, ownerId, id) => {
      const key = `${kind}|${territoryId}|${ownerId}`;
      if (!groups.has(key)) groups.set(key, { kind, territoryId, ownerId, ids: [] });
      groups.get(key).ids.push(id);
    };
    for (const m of matched) {
      const record = byKey.get(`${m.kind}:${m.record_id}`);
      const ownerChange = body.set_owner === true && m.owner_id && record.owner_id !== m.owner_id;
      if (record.territory_id === m.territory_id && !ownerChange) continue;
      addToGroup(m.kind, m.territory_id, ownerChange ? m.owner_id : '', m.record_id);
    }
    if (body.clear_unmatched === true) {
      for (const u of unmatched) {
        if (byKey.get(`${u.kind}:${u.record_id}`).territory_id) addToGroup(u.kind, null, '', u.record_id);
      }
    }

    let updated = 0;
    const now = new Date().toISOString();
    for (const group of groups.values()) {
      const table = group.kind === 'lead' ? 'leads' : 'companies';
      const patch = { territory_id: group.territoryId, updated_at: now };
      if (group.ownerId) patch.owner_id = group.ownerId;
      for (const ids of chunks(group.ids, UPDATE_CHUNK)) {
        const { data, error } = await crm(req).from(table).update(patch)
          .eq('tenant_id', req.tenantId).in('id', ids).select('id');
        if (error) throw error;
        updated += (data || []).length;
      }
    }
    res.json({ matched: matched.length, unmatched, updated });
  }));

  // GET /territories/rebalance -> accounts, leads and pipeline per territory and per owner, from saved territory_id
  app.get('/territories/rebalance', route(async (req, res) => {
    const includeLeads = req.query.include_leads === 'true';
    const [territories, accounts, deals, leads] = await Promise.all([
      loadTerritories(req), loadAccounts(req), loadDeals(req), includeLeads ? loadLeads(req) : Promise.resolve([])
    ]);
    const known = new Set(territories.map((t) => t.id));
    const assignments = [
      ...accounts.filter((a) => known.has(a.territory_id)).map((a) => ({ record_id: a.id, kind: 'account', territory_id: a.territory_id })),
      ...leads.filter((l) => known.has(l.territory_id)).map((l) => ({ record_id: l.id, kind: 'lead', territory_id: l.territory_id }))
    ];
    const unassigned = accounts.filter((a) => !known.has(a.territory_id)).map((a) => a.id);
    res.json(rebalanceReport(territories, assignments, deals, unassigned));
  }));

  app.post('/territories', route(async (req, res) => {
    const fields = parseTerritory(req.body, { isId });
    const { data, error } = await crm(req).from('territories')
      .insert([{ tenant_id: req.tenantId, ...fields }]).select('*');
    if (error) throw error;
    res.status(201).json(data[0]);
  }));

  app.get('/territories/:id', route(async (req, res) => {
    const { data, error } = await crm(req).from('territories').select('*')
      .eq('id', req.params.id).eq('tenant_id', req.tenantId).maybeSingle();
    if (error) throw error;
    if (!data) throw httpError(404, 'Territory not found');
    res.json(data);
  }));

  app.put('/territories/:id', route(async (req, res) => {
    const fields = parseTerritory(req.body, { isId, partial: true });
    if (!Object.keys(fields).length) throw new Error('Nothing to change');
    const { data, error } = await crm(req).from('territories')
      .update({ ...fields, updated_at: new Date().toISOString() })
      .eq('id', req.params.id).eq('tenant_id', req.tenantId).select('*');
    if (error) throw error;
    if (!data || !data.length) throw httpError(404, 'Territory not found');
    res.json(data[0]);
  }));

  app.delete('/territories/:id', route(async (req, res) => {
    const { data, error } = await crm(req).from('territories').delete()
      .eq('id', req.params.id).eq('tenant_id', req.tenantId).select('id');
    if (error) throw error;
    if (!data || !data.length) throw httpError(404, 'Territory not found');
    res.status(204).end();
  }));
};
