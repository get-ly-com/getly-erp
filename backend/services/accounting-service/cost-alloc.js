// Cost centre hierarchy and cost allocation routes.
// Cost centres themselves live in accounting.cost_centers (created long ago; /cost-centers in server.js);
// this file adds the parent link, a rolled-up tree, allocation rules and step-down allocation runs.
// The maths lives in ./cost-alloc-calc.js; this file only validates input and talks to the database.
const { buildTree, wouldCreateCycle, rollUp, validateRule, runAllocation } = require('./cost-alloc-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const MAX_NAME = 120;

module.exports = function registerCostAlloc(app, { sendError, UUID }) {
  const accounting = (req) => req.db.schema('accounting');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const parsePeriod = (source, required = true) => {
    const { period_start: start, period_end: end } = source || {};
    if (!required && !start && !end) return null;
    if (!DATE.test(start || '') || !DATE.test(end || '')) throw badRequest('period_start and period_end must be YYYY-MM-DD');
    if (end < start) throw badRequest('period_end must be on or after period_start');
    return { start, end };
  };

  const parseId = (value, label) => {
    if (!UUID.test(String(value || ''))) throw badRequest(`Invalid ${label}`);
    return value;
  };

  const parseText = (value, label) => {
    if (typeof value !== 'string' || !value.trim() || value.trim().length > MAX_NAME) {
      throw badRequest(`${label} is required (up to ${MAX_NAME} characters)`);
    }
    return value.trim();
  };

  const toCentre = (row) => ({ id: row.id, code: row.code, name: row.name, parentId: row.parent_id || null, isActive: row.is_active });

  const loadCentres = async (req) => {
    const { data, error } = await accounting(req).from('cost_centers')
      .select('id, code, name, parent_id, is_active')
      .eq('tenant_id', req.tenantId)
      .order('code');
    if (error) throw error;
    return (data || []).map(toCentre);
  };

  // Expense cost per centre for the period, from the ledger (posted journal lines, closing entries excluded)
  const loadCosts = async (req, period) => {
    const { data, error } = await accounting(req).rpc('pl_by_cost_center', { p_tenant: req.tenantId, p_from: period.start, p_to: period.end });
    if (error) throw error;
    const costs = {};
    (data || []).filter((row) => row.cost_center_id).forEach((row) => { costs[row.cost_center_id] = Number(row.expenses) || 0; });
    const unassigned = (data || []).filter((row) => !row.cost_center_id).reduce((sum, row) => sum + (Number(row.expenses) || 0), 0);
    return { costs, unassigned };
  };

  const parseParent = (value, centres, id) => {
    if (value === null || value === undefined || value === '') return null;
    parseId(value, 'parent cost centre');
    if (!centres.some((centre) => centre.id === value)) throw notFound('Parent cost centre not found');
    if (id && wouldCreateCycle(centres, id, value)) throw badRequest('A cost centre cannot sit under itself or one of its own children');
    return value;
  };

  // ---- Cost centres with a parent link -------------------------------------------------------

  app.get('/cost-alloc/cost-centres', async (req, res) => {
    try {
      res.json(await loadCentres(req));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/cost-alloc/cost-centres', async (req, res) => {
    try {
      const body = req.body || {};
      const code = parseText(body.code, 'Code');
      const name = parseText(body.name, 'Name');
      const parentId = parseParent(body.parent_id, await loadCentres(req), null);
      const { data, error } = await accounting(req).from('cost_centers')
        .insert([{ tenant_id: req.tenantId, code, name, parent_id: parentId }])
        .select('id, code, name, parent_id, is_active');
      if (error) throw error;
      res.status(201).json(toCentre(data[0]));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/cost-alloc/cost-centres/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'cost centre id');
      const body = req.body || {};
      const centres = await loadCentres(req);
      if (!centres.some((centre) => centre.id === id)) throw notFound('Cost centre not found');
      const updates = {};
      if (body.name !== undefined) updates.name = parseText(body.name, 'Name');
      if (body.is_active !== undefined) updates.is_active = Boolean(body.is_active);
      if (body.parent_id !== undefined) updates.parent_id = parseParent(body.parent_id, centres, id);
      if (!Object.keys(updates).length) throw badRequest('Nothing to change');
      const { data, error } = await accounting(req).from('cost_centers')
        .update(updates).eq('id', id).eq('tenant_id', req.tenantId)
        .select('id, code, name, parent_id, is_active');
      if (error) throw error;
      if (!data.length) throw notFound('Cost centre not found');
      res.json(toCentre(data[0]));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Tree with own and rolled-up cost. Without a period the amounts are zero.
  app.get('/cost-alloc/cost-centres/tree', async (req, res) => {
    try {
      const period = parsePeriod(req.query, false);
      const centres = await loadCentres(req);
      if (!period) return res.json({ period: null, tree: buildTree(centres) });
      const { costs, unassigned } = await loadCosts(req, period);
      const rolled = rollUp(centres, costs);
      res.json({ period, tree: rolled.tree, total: rolled.total, unassigned });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Allocation rules ----------------------------------------------------------------------

  const ruleToCalc = (row) => ({
    id: row.id,
    name: row.name,
    sequence: row.sequence,
    sourceId: row.source_cost_center_id,
    method: row.method,
    driverName: row.driver_name,
    targets: (row.targets || []).map((target) => ({
      targetId: target.cost_center_id, percent: target.percent, driverValue: target.driver_value,
    })),
  });

  const parseRuleBody = (body, centres) => {
    const name = parseText(body.name, 'Rule name');
    const sourceId = parseId(body.source_cost_center_id, 'source cost centre');
    const method = body.method;
    const driverName = method === 'driver' ? parseText(body.driver_name, 'Driver name') : null;
    const sequence = body.sequence === undefined ? 1 : Number(body.sequence);
    if (!Number.isInteger(sequence) || sequence < 1 || sequence > 10000) throw badRequest('Sequence must be a whole number from 1 to 10000');
    if (!Array.isArray(body.targets)) throw badRequest('targets must be a list');
    const checked = validateRule({
      sourceId, method, driverName,
      targets: body.targets.map((target) => ({
        targetId: parseId(target && target.cost_center_id, 'target cost centre'), percent: target.percent, driverValue: target.driver_value,
      })),
    });
    const known = new Set(centres.map((centre) => centre.id));
    if (!known.has(sourceId)) throw notFound('Source cost centre not found');
    if (checked.targets.some((target) => !known.has(target.targetId))) throw notFound('Target cost centre not found');
    const targets = checked.targets.map((target) => (method === 'percent'
      ? { cost_center_id: target.targetId, percent: target.percent }
      : { cost_center_id: target.targetId, driver_value: target.driverValue }));
    const isActive = body.is_active === undefined ? true : Boolean(body.is_active);
    return { name, source_cost_center_id: sourceId, method, driver_name: driverName, sequence, targets, is_active: isActive };
  };

  const assertOneActiveRule = async (req, rule, ownId) => {
    if (!rule.is_active) return;
    let query = accounting(req).from('cost_alloc_rules').select('id')
      .eq('tenant_id', req.tenantId).eq('source_cost_center_id', rule.source_cost_center_id).eq('is_active', true);
    if (ownId) query = query.neq('id', ownId);
    const { data, error } = await query;
    if (error) throw error;
    if (data && data.length) throw Object.assign(new Error('That source cost centre already has an active rule'), { status: 409 });
  };

  app.get('/cost-alloc/rules', async (req, res) => {
    try {
      const { data, error } = await accounting(req).from('cost_alloc_rules').select('*')
        .eq('tenant_id', req.tenantId).order('sequence').order('name');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/cost-alloc/rules/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'rule id');
      const { data, error } = await accounting(req).from('cost_alloc_rules').select('*')
        .eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
      if (error) throw error;
      if (!data) throw notFound('Allocation rule not found');
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/cost-alloc/rules', async (req, res) => {
    try {
      const rule = parseRuleBody(req.body || {}, await loadCentres(req));
      await assertOneActiveRule(req, rule, null);
      const { data, error } = await accounting(req).from('cost_alloc_rules')
        .insert([{ tenant_id: req.tenantId, ...rule }]).select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/cost-alloc/rules/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'rule id');
      const rule = parseRuleBody(req.body || {}, await loadCentres(req));
      await assertOneActiveRule(req, rule, id);
      const { data, error } = await accounting(req).from('cost_alloc_rules')
        .update({ ...rule, updated_at: new Date().toISOString() })
        .eq('id', id).eq('tenant_id', req.tenantId).select();
      if (error) throw error;
      if (!data.length) throw notFound('Allocation rule not found');
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/cost-alloc/rules/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'rule id');
      const { data, error } = await accounting(req).from('cost_alloc_rules')
        .delete().eq('id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data.length) throw notFound('Allocation rule not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Allocation runs -----------------------------------------------------------------------

  // Adds codes and names so the table can be shown as is
  const describe = (result, centres) => {
    const byId = new Map(centres.map((centre) => [centre.id, centre]));
    const label = (id) => ({ code: byId.get(id)?.code ?? null, name: byId.get(id)?.name ?? null });
    return {
      ...result,
      steps: result.steps.map((step) => ({
        ...step,
        source: label(step.sourceId),
        lines: step.lines.map((line) => ({ ...line, target: label(line.targetId) })),
      })),
      table: result.table.map((row) => ({ ...row, ...label(row.centreId) })),
    };
  };

  const computeRun = async (req, period) => {
    const [centres, { costs, unassigned }, rules] = await Promise.all([
      loadCentres(req),
      loadCosts(req, period),
      accounting(req).from('cost_alloc_rules').select('*').eq('tenant_id', req.tenantId).eq('is_active', true),
    ]);
    if (rules.error) throw rules.error;
    const result = runAllocation({ costs, rules: (rules.data || []).map(ruleToCalc) });
    return { period, unassigned, ...describe(result, centres) };
  };

  const saveRun = async (req, run, notes) => {
    const { data, error } = await accounting(req).from('cost_alloc_runs')
      .insert([{ tenant_id: req.tenantId, period_start: run.period.start, period_end: run.period.end, total_cost: run.totalCost, result: run, notes }])
      .select();
    if (error) throw error;
    const saved = data[0];
    const lines = run.steps.flatMap((step) => step.lines.map((line) => ({
      tenant_id: req.tenantId, run_id: saved.id, step_order: step.order, rule_id: step.ruleId,
      source_cost_center_id: step.sourceId, target_cost_center_id: line.targetId, amount: line.amount,
    })));
    if (lines.length) {
      const inserted = await accounting(req).from('cost_alloc_run_lines').insert(lines);
      if (inserted.error) {
        // No half-saved runs: take the header away again before reporting the failure
        await accounting(req).from('cost_alloc_runs').delete().eq('id', saved.id).eq('tenant_id', req.tenantId);
        throw inserted.error;
      }
    }
    return saved;
  };

  // Body: period_start, period_end, save (default false = preview), notes
  app.post('/cost-alloc/runs', async (req, res) => {
    try {
      const body = req.body || {};
      const period = parsePeriod(body);
      const run = await computeRun(req, period);
      if (body.save !== true) return res.json({ preview: true, ...run });
      if (!run.reconciled) throw badRequest('Allocation does not reconcile to the cent, so it was not saved');
      const notes = typeof body.notes === 'string' ? body.notes.trim().slice(0, 1000) || null : null;
      const saved = await saveRun(req, run, notes);
      res.status(201).json({ preview: false, id: saved.id, created_at: saved.created_at, ...run });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/cost-alloc/runs', async (req, res) => {
    try {
      const period = parsePeriod(req.query, false);
      let query = accounting(req).from('cost_alloc_runs')
        .select('id, period_start, period_end, total_cost, notes, created_by, created_at')
        .eq('tenant_id', req.tenantId);
      if (period) query = query.gte('period_start', period.start).lte('period_end', period.end);
      const { data, error } = await query.order('created_at', { ascending: false }).limit(200);
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/cost-alloc/runs/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'run id');
      const { data, error } = await accounting(req).from('cost_alloc_runs')
        .select('*, cost_alloc_run_lines(step_order, rule_id, source_cost_center_id, target_cost_center_id, amount)')
        .eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
      if (error) throw error;
      if (!data) throw notFound('Allocation run not found');
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/cost-alloc/runs/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'run id');
      const { data, error } = await accounting(req).from('cost_alloc_runs')
        .delete().eq('id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data.length) throw notFound('Allocation run not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });
};
