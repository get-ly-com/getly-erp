// Collaborative S&OP (Sales & Operations Planning) routes.
// A cycle is one calendar month. It starts from the statistical forecast already saved by
// ./demand-forecast.js (inventory.demand_forecast_runs / demand_forecast_results) and adds a
// workflow on top: demand planning, supply/operations and finance each propose a number for the
// period, with a note, and one person records the consensus plan the business agrees to run with.
// Tables: inventory.sop_cycles (migration 6373), inventory.sop_proposals (migration 6373).
const { parsePeriodMonth, validateRole, validateQty, validateNote, summarizeCycle } = require('./sop-calc');
const { sendPlanError } = require('./warehouse-route-errors');

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
const notFound = (message) => Object.assign(new Error(message), { status: 404 });

module.exports = function registerSop(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('inventory');
  const cycles = (req) => schema(req).from('sop_cycles');
  const proposals = (req) => schema(req).from('sop_proposals');

  // The statistical starting point for a cycle: the sum of the next forecasted period across the
  // run's items (or one item, if the cycle is scoped to one). The run's own horizon periods are not
  // stored by month, so this takes the nearest forecast value (index 0) as the period's baseline.
  const baselineFor = async (req, run_id, item_id) => {
    if (!run_id) return null;
    let query = schema(req).from('demand_forecast_results').select('forecast, item_id')
      .eq('tenant_id', req.tenantId).eq('run_id', run_id);
    if (item_id) query = query.eq('item_id', item_id);
    const { data, error } = await query;
    if (error) throw error;
    if (!data || data.length === 0) return null;
    const total = data.reduce((sum, row) => sum + (Number(row.forecast?.[0]) || 0), 0);
    return Math.round(total * 100) / 100;
  };

  const loadCycle = async (req, id) => {
    if (!UUID.test(id || '')) throw badRequest('Choose a valid cycle');
    const { data, error } = await cycles(req).select('*').eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('S&OP cycle not found');
    return data;
  };

  // One cycle per tenant per month. Optionally anchored to an existing forecast run (and one item in it).
  app.post('/sop/cycles', async (req, res) => {
    try {
      const period_month = parsePeriodMonth(req.body.period);
      const run_id = req.body.forecast_run_id ? String(req.body.forecast_run_id) : null;
      if (run_id && !UUID.test(run_id)) throw badRequest('Choose a valid forecast run');
      const item_id = req.body.item_id ? String(req.body.item_id) : null;
      if (item_id && !UUID.test(item_id)) throw badRequest('Choose a valid item');
      if (item_id && !run_id) throw badRequest('An item can only be set together with a forecast run');

      const { data, error } = await cycles(req).insert({
        tenant_id: req.tenantId,
        period_month,
        forecast_run_id: run_id,
        item_id
      }).select().single();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendPlanError(res, sendError, error);
    }
  });

  app.get('/sop/cycles', async (req, res) => {
    try {
      const { data, error } = await cycles(req).select('*')
        .eq('tenant_id', req.tenantId)
        .order('period_month', { ascending: false })
        .limit(100);
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // The cycle, every stakeholder's current position, and the baseline it started from.
  app.get('/sop/cycles/:id', async (req, res) => {
    try {
      const cycle = await loadCycle(req, req.params.id);
      const { data: rows, error } = await proposals(req)
        .select('role, proposed_qty, note, created_by, created_at')
        .eq('tenant_id', req.tenantId).eq('cycle_id', cycle.id)
        .order('created_at', { ascending: true });
      if (error) throw error;
      const baselineQty = await baselineFor(req, cycle.forecast_run_id, cycle.item_id);
      res.json({ ...cycle, ...summarizeCycle({ proposals: rows || [], baselineQty }), proposal_log: rows || [] });
    } catch (error) {
      sendPlanError(res, sendError, error);
    }
  });

  // One stakeholder's proposed number and note for the period. Submitting again records a new
  // position; earlier ones stay in the log so the discussion that led to the consensus is kept.
  app.post('/sop/cycles/:id/proposals', async (req, res) => {
    try {
      const cycle = await loadCycle(req, req.params.id);
      if (cycle.status === 'agreed') throw badRequest('This cycle already has an agreed plan');
      const role = validateRole(req.body.role);
      const proposed_qty = validateQty(req.body.proposed_qty);
      const note = validateNote(req.body.note);

      const { data, error } = await proposals(req).insert({
        tenant_id: req.tenantId,
        cycle_id: cycle.id,
        role,
        proposed_qty,
        note
      }).select().single();
      if (error) throw error;

      if (cycle.status === 'draft') {
        const { error: statusError } = await cycles(req).update({ status: 'in_review', updated_at: new Date().toISOString() })
          .eq('id', cycle.id).eq('tenant_id', req.tenantId);
        if (statusError) throw statusError;
      }
      res.status(201).json(data);
    } catch (error) {
      sendPlanError(res, sendError, error);
    }
  });

  // Records the one agreed number for the period. Needs at least one proposal from each stakeholder.
  // The readiness check here is just a friendlier error message; inventory.agree_sop_cycle (migration
  // 6373) enforces the same rule in the database, and sets agreed_by from auth.uid() itself.
  app.post('/sop/cycles/:id/agree', async (req, res) => {
    try {
      const cycle = await loadCycle(req, req.params.id);
      if (cycle.status === 'agreed') throw badRequest('This cycle already has an agreed plan');
      const { data: rows, error } = await proposals(req)
        .select('role, proposed_qty, note, created_at')
        .eq('tenant_id', req.tenantId).eq('cycle_id', cycle.id)
        .order('created_at', { ascending: true });
      if (error) throw error;
      const summary = summarizeCycle({ proposals: rows || [] });
      if (!summary.ready_for_consensus) throw badRequest('Demand planning, supply and finance must each propose a number first');

      const consensus_qty = validateQty(req.body.consensus_qty);
      const consensus_note = validateNote(req.body.consensus_note);
      const { data: agreed, error: rpcError } = await schema(req).rpc('agree_sop_cycle', {
        p_tenant: req.tenantId,
        p_cycle: cycle.id,
        p_qty: consensus_qty,
        p_note: consensus_note
      });
      if (rpcError) throw rpcError;
      res.json(agreed);
    } catch (error) {
      sendPlanError(res, sendError, error);
    }
  });
};
