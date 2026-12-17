// Labour planning routes: preview a labour plan from pick tasks and workers, save it, and read a saved plan.
// The planning maths lives in ./labour-plan-calc.js; this file only validates input and talks to the database.
const { computeLabourPlan } = require('./labour-plan-calc');

const MAX_TASKS = 5000;
const MAX_WORKERS = 500;

module.exports = function registerLabourPlan(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('inventory');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = () => Object.assign(new Error('Labour plan not found'), { status: 404 });

  // No transaction through the API client, so a plan header whose rows failed to save is removed.
  // If the removal is refused, the orphan header is logged so it can be cleared.
  const removeOrphanHeader = async (req, planId) => {
    const { error } = await schema(req).from('labour_plans').delete().eq('id', planId).eq('tenant_id', req.tenantId);
    if (error) console.error(`Labour plan ${planId} was left without assignments and could not be removed:`, error.message);
  };

  const toTask = (row) => ({
    id: row?.id,
    zone: row?.zone,
    standardMinutes: row?.standard_minutes,
  });

  const toWorker = (row) => ({
    id: row?.id,
    hoursAvailable: row?.hours_available,
    zones: row?.zones,
  });

  const planFromBody = (body) => {
    if (!Array.isArray(body.tasks)) throw badRequest('tasks must be a list');
    if (!Array.isArray(body.workers)) throw badRequest('workers must be a list');
    if (body.tasks.length > MAX_TASKS) throw badRequest(`Plan at most ${MAX_TASKS} tasks at a time`);
    if (body.workers.length > MAX_WORKERS) throw badRequest(`Plan at most ${MAX_WORKERS} workers at a time`);
    try {
      return computeLabourPlan(
        body.tasks.map(toTask),
        body.workers.map(toWorker),
        { utilisation: body.utilisation ?? 1 },
      );
    } catch (error) {
      if (error instanceof TypeError) throw badRequest(error.message);
      throw error;
    }
  };

  // One row per assignment, plus one row per unassigned task (worker_id null, reason set).
  const rowsFor = (tenantId, planId, plan) => [
    ...plan.assignments.map((row) => ({
      tenant_id: tenantId,
      plan_id: planId,
      task_id: String(row.taskId),
      zone: row.zone,
      worker_id: String(row.workerId),
      hours: row.hours,
      reason: null,
    })),
    ...plan.unassigned.map((row) => ({
      tenant_id: tenantId,
      plan_id: planId,
      task_id: row.taskId === null ? null : String(row.taskId),
      zone: row.zone,
      worker_id: null,
      hours: row.hours,
      reason: row.reason,
    })),
  ];

  app.post('/labour-plans/preview', (req, res) => {
    try {
      res.json(planFromBody(req.body || {}));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/labour-plans', async (req, res) => {
    let planId = null;
    try {
      const body = req.body || {};
      const name = typeof body.name === 'string' ? body.name.trim() : '';
      if (!name) throw badRequest('Plan name is required');
      const plan = planFromBody(body);
      const utilisation = body.utilisation ?? 1;

      const { data: saved, error: planError } = await schema(req).from('labour_plans')
        .insert([{ tenant_id: req.tenantId, name, utilisation }])
        .select();
      if (planError) throw planError;
      planId = saved?.[0]?.id ?? null;
      if (!planId) throw Object.assign(new Error('The labour plan could not be saved'), { status: 500 });

      const rows = rowsFor(req.tenantId, planId, plan);
      if (rows.length > 0) {
        const { error: rowsError } = await schema(req).from('labour_assignments').insert(rows);
        if (rowsError) throw rowsError;
      }
      res.status(201).json({ id: planId, ...plan });
    } catch (error) {
      if (planId) await removeOrphanHeader(req, planId);
      sendError(res, error);
    }
  });

  app.get('/labour-plans/:id', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw notFound();
      const { data: plan, error: planError } = await schema(req).from('labour_plans').select('*')
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (planError) throw planError;
      if (!plan) throw notFound();

      const { data: rows, error: rowsError } = await schema(req).from('labour_assignments').select('*')
        .eq('plan_id', plan.id)
        .eq('tenant_id', req.tenantId)
        .order('zone')
        .order('task_id');
      if (rowsError) throw rowsError;
      res.json({ ...plan, assignments: rows || [] });
    } catch (error) {
      sendError(res, error);
    }
  });
};
