// Collaborative S&OP (Sales & Operations Planning) routes, wired onto the REAL live schema:
// inventory.sop_cycles / sop_steps / sop_plan_lines / sop_scenarios, already live in production
// before this file existed. A cycle is one month; it walks demand -> supply -> finance ->
// consensus -> approved. inventory.sop_cycle_create seeds the four steps and copies the plan
// lines straight from the existing item forecast (inventory.demand_forecasts), so a cycle cannot
// be opened until that forecast has been run.
// Every write goes through the live functions below, which already enforce tenant membership,
// manager-only actions (delete, reopen, apply-consensus, signing off "consensus") and step
// ordering themselves -- same as ./returns.js and hr-service/equity.js, this module never
// re-checks any of that in Node; the database decides.
const { sendPlanError } = require('./warehouse-route-errors');

const STEPS = ['demand', 'supply', 'finance', 'consensus'];
const PERIOD = /^\d{4}-\d{2}(-\d{2})?$/;
const MAX_NOTE = 4000;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

// Accepts "YYYY-MM" or "YYYY-MM-DD"; inventory.sop_cycle_create truncates to the first of the
// month itself, so either form lands on the same cycle.
const periodDate = (value) => {
  if (typeof value !== 'string' || !PERIOD.test(value)) throw badRequest('Period must be a month, YYYY-MM or YYYY-MM-DD');
  return value.length === 7 ? `${value}-01` : value;
};

const validStep = (value) => {
  if (!STEPS.includes(value)) throw badRequest(`Step must be one of ${STEPS.join(', ')}`);
  return value;
};

const optionalText = (value, max = MAX_NOTE) => {
  if (value === undefined) return undefined; // leave the column as it is
  if (value === null || value === '') return null;
  if (typeof value !== 'string') throw badRequest('That note must be text');
  return value.slice(0, max);
};

const optionalNumberStr = (value) => {
  if (value === undefined || value === null || value === '') return null;
  if (!Number.isFinite(Number(value))) throw badRequest('Enter a valid number');
  return String(value);
};

module.exports = function registerSop(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('inventory');
  const rpc = async (req, name, args) => {
    const { data, error } = await schema(req).rpc(name, { p_tenant: req.tenantId, ...args });
    if (error) throw error;
    return data;
  };
  const uuid = (value, label) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw badRequest(`Choose a valid ${label}`);
    return value;
  };
  const optionalUuid = (value, label) => (value === undefined || value === null || value === '' ? null : uuid(value, label));
  const handle = (fn) => async (req, res) => {
    try {
      await fn(req, res);
    } catch (error) {
      sendPlanError(res, sendError, error);
    }
  };
  const cycleDetail = (req, id) => rpc(req, 'sop_cycle_get', { p_id: id });

  // GET /sop/overview -> inventory.sop_overview: cycles (with demand/consensus totals), scenarios,
  // tenant members, categories, has_forecast and is_manager.
  app.get('/sop/overview', handle(async (req, res) => {
    res.json(await rpc(req, 'sop_overview', {}));
  }));

  // POST /sop/cycles  body { period, months? } -> inventory.sop_cycle_create
  // Raises if there is no forecast to seed the plan lines from, or a cycle already exists for that month.
  app.post('/sop/cycles', handle(async (req, res) => {
    const body = req.body || {};
    const p_period = periodDate(body.period);
    const p_months = body.months === undefined || body.months === null || body.months === '' ? null : Number(body.months);
    if (p_months !== null && !Number.isInteger(p_months)) throw badRequest('Months must be a whole number');
    const id = await rpc(req, 'sop_cycle_create', { p_period, p_months });
    res.status(201).json(await cycleDetail(req, id));
  }));

  // GET /sop/cycles/:id -> inventory.sop_cycle_get: cycle, steps (owner + sign-off), plan lines with
  // revenue/cost, totals, is_manager and the caller's own id.
  app.get('/sop/cycles/:id', handle(async (req, res) => {
    res.json(await cycleDetail(req, uuid(req.params.id, 'cycle')));
  }));

  // DELETE /sop/cycles/:id -> inventory.sop_cycle_delete (manager-only; only while not yet approved)
  app.delete('/sop/cycles/:id', handle(async (req, res) => {
    await rpc(req, 'sop_cycle_delete', { p_id: uuid(req.params.id, 'cycle') });
    res.status(204).end();
  }));

  // PUT /sop/cycles/:id/steps/:step  body { owner_id?, notes? } -> inventory.sop_step_save
  app.put('/sop/cycles/:id/steps/:step', handle(async (req, res) => {
    const body = req.body || {};
    const cycleId = uuid(req.params.id, 'cycle');
    await rpc(req, 'sop_step_save', {
      p_cycle: cycleId,
      p_step: validStep(req.params.step),
      p_owner: optionalUuid(body.owner_id, 'owner'),
      p_notes: optionalText(body.notes) ?? null
    });
    res.json(await cycleDetail(req, cycleId));
  }));

  // POST /sop/cycles/:id/steps/:step/signoff -> inventory.sop_step_signoff
  // Signs off the CURRENT step (must match the cycle's status) and advances it; the owner or a
  // manager only, and "consensus" needs a manager. Returns the cycle's new status.
  app.post('/sop/cycles/:id/steps/:step/signoff', handle(async (req, res) => {
    const cycleId = uuid(req.params.id, 'cycle');
    const status = await rpc(req, 'sop_step_signoff', { p_cycle: cycleId, p_step: validStep(req.params.step) });
    res.json({ status, cycle: await cycleDetail(req, cycleId) });
  }));

  // POST /sop/cycles/:id/steps/:step/reopen -> inventory.sop_step_reopen (manager-only)
  // Reopens a signed-off step and every step after it; returns the cycle's new status.
  app.post('/sop/cycles/:id/steps/:step/reopen', handle(async (req, res) => {
    const cycleId = uuid(req.params.id, 'cycle');
    const status = await rpc(req, 'sop_step_reopen', { p_cycle: cycleId, p_step: validStep(req.params.step) });
    res.json({ status, cycle: await cycleDetail(req, cycleId) });
  }));

  // PUT /sop/lines/:id  body { supply?, consensus? } -> inventory.sop_line_save
  // Blocked once the cycle is approved; a manager reopens the consensus step to change it then.
  app.put('/sop/lines/:id', handle(async (req, res) => {
    const body = req.body || {};
    res.json(await rpc(req, 'sop_line_save', {
      p_line: uuid(req.params.id, 'plan line'),
      p_supply: optionalNumberStr(body.supply),
      p_consensus: optionalNumberStr(body.consensus)
    }));
  }));

  // POST /sop/cycles/:id/apply-consensus -> inventory.sop_apply_consensus (manager-only)
  // Cycle must already be 'approved'. Pushes the consensus numbers back into the forecast as
  // per-category overrides (inventory.sp_apply_override) for every month that still has a forecast.
  app.post('/sop/cycles/:id/apply-consensus', handle(async (req, res) => {
    res.json(await rpc(req, 'sop_apply_consensus', { p_cycle: uuid(req.params.id, 'cycle') }));
  }));

  // POST /sop/scenarios  body { id?, name, demand_pct?, lead_pct?, service_level?, category_id?,
  // horizon_months?, cycle_id? } -> inventory.scenario_save, which runs inventory.scenario_run
  // itself and stores the results on the scenario row. The what-if numbers and their bounds are
  // validated by the function (mfg.num/mfg.txt), not duplicated here.
  app.post('/sop/scenarios', handle(async (req, res) => {
    const body = req.body || {};
    const id = await rpc(req, 'scenario_save', { p_id: optionalUuid(body.id, 'scenario'), p_data: body });
    res.status(body.id ? 200 : 201).json({ id });
  }));
};
