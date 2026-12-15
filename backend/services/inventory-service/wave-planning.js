// Wave planning routes: preview a wave plan from open orders, save it, and read a saved plan.
// The planning maths lives in ./wave-planning-calc.js; this file only validates input and talks to the database.
const { computeWaves } = require('./wave-planning-calc');

const MAX_ORDERS = 5000;

module.exports = function registerWavePlanning(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('inventory');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = () => Object.assign(new Error('Wave plan not found'), { status: 404 });

  // No transaction through the API client, so a plan header whose rows failed to save is removed.
  // If the removal is refused, the orphan header is logged so it can be cleared.
  const removeOrphanHeader = async (req, planId) => {
    const { error } = await schema(req).from('wave_plans').delete().eq('id', planId).eq('tenant_id', req.tenantId);
    if (error) console.error(`Wave plan ${planId} was left without orders and could not be removed:`, error.message);
  };

  const toOrder = (row) => ({
    id: row?.id,
    cutOff: row?.cut_off,
    zone: row?.zone,
    priority: row?.priority,
    lines: row?.lines,
    units: row?.units,
    allowSplit: row?.allow_split === true,
  });

  const planFromBody = (body) => {
    if (!Array.isArray(body.orders)) throw badRequest('orders must be a list');
    if (body.orders.length > MAX_ORDERS) throw badRequest(`Plan at most ${MAX_ORDERS} orders at a time`);
    try {
      return computeWaves(body.orders.map(toOrder), { maxLines: body.max_lines, maxUnits: body.max_units });
    } catch (error) {
      if (error instanceof TypeError) throw badRequest(error.message);
      throw error;
    }
  };

  // One row per order share per wave, so a split order shows up once for each wave it lands in.
  const rowsFor = (tenantId, planId, waves) => waves.flatMap((wave) => wave.orders.map((row) => ({
    tenant_id: tenantId,
    plan_id: planId,
    wave_number: wave.waveNumber,
    cut_off: wave.cutOff,
    zone: wave.zone,
    priority: wave.priority,
    order_id: String(row.orderId),
    lines: row.lines,
    units: row.units,
    partial: row.partial,
  })));

  app.post('/wave-plans/preview', (req, res) => {
    try {
      res.json(planFromBody(req.body || {}));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/wave-plans', async (req, res) => {
    let planId = null;
    try {
      const body = req.body || {};
      const name = typeof body.name === 'string' ? body.name.trim() : '';
      if (!name) throw badRequest('Plan name is required');
      const plan = planFromBody(body);

      const { data: saved, error: planError } = await schema(req).from('wave_plans')
        .insert([{ tenant_id: req.tenantId, name, max_lines: body.max_lines, max_units: body.max_units }])
        .select();
      if (planError) throw planError;
      planId = saved?.[0]?.id ?? null;
      if (!planId) throw Object.assign(new Error('The wave plan could not be saved'), { status: 500 });

      const rows = rowsFor(req.tenantId, planId, plan.waves);
      if (rows.length > 0) {
        const { error: rowsError } = await schema(req).from('wave_orders').insert(rows);
        if (rowsError) throw rowsError;
      }
      res.status(201).json({ id: planId, waveCount: plan.waves.length, waves: plan.waves, leftOut: plan.leftOut });
    } catch (error) {
      if (planId) await removeOrphanHeader(req, planId);
      sendError(res, error);
    }
  });

  app.get('/wave-plans/:id', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw notFound();
      const { data: plan, error: planError } = await schema(req).from('wave_plans').select('*')
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (planError) throw planError;
      if (!plan) throw notFound();

      const { data: rows, error: rowsError } = await schema(req).from('wave_orders').select('*')
        .eq('plan_id', plan.id)
        .eq('tenant_id', req.tenantId)
        .order('wave_number')
        .order('order_id');
      if (rowsError) throw rowsError;
      res.json({ ...plan, orders: rows || [] });
    } catch (error) {
      sendError(res, error);
    }
  });
};
