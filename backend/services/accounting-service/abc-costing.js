// Activity-based costing routes: cost pools per period, the units each cost object used, and the allocation report.
// The allocation maths lives in ./abc-costing-calc.js; this file only validates input and talks to the database.
const { computeAbc } = require('./abc-costing-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;

module.exports = function registerAbcCosting(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('costing');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const parsePeriod = (query) => {
    const { period_start: start, period_end: end } = query;
    if (!DATE.test(start || '') || !DATE.test(end || '')) throw badRequest('period_start and period_end must be YYYY-MM-DD');
    if (end < start) throw badRequest('period_end must be on or after period_start');
    return { start, end };
  };

  app.get('/abc-costing/activities', async (req, res) => {
    try {
      const { start, end } = parsePeriod(req.query);
      const { data, error } = await schema(req).from('activities').select('*')
        .eq('tenant_id', req.tenantId)
        .gte('period_start', start)
        .lte('period_end', end)
        .order('name');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/abc-costing/activities', async (req, res) => {
    try {
      const { name, pool_amount: poolAmount, notes } = req.body || {};
      if (!name || typeof name !== 'string') throw badRequest('Activity name is required');
      const period = parsePeriod(req.body || {});
      const pool = Number(poolAmount);
      if (!Number.isFinite(pool) || pool < 0) throw badRequest('Cost pool must be zero or more');

      const { data, error } = await schema(req).from('activities')
        .insert([{ tenant_id: req.tenantId, name: name.trim(), pool_amount: pool, period_start: period.start, period_end: period.end, notes: notes || null }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/abc-costing/activities/:id/drivers', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Invalid activity id');
      const { driver_name: driverName, cost_object: costObject, units } = req.body || {};
      if (!driverName || !costObject) throw badRequest('Driver name and cost object are required');
      const count = Number(units);
      if (!Number.isFinite(count) || count < 0) throw badRequest('Units must be zero or more');

      const { data, error } = await schema(req).from('activity_drivers')
        .upsert([{ tenant_id: req.tenantId, activity_id: req.params.id, driver_name: driverName.trim(), cost_object: costObject.trim(), units: count }], { onConflict: 'activity_id,cost_object' })
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/abc-costing/report', async (req, res) => {
    try {
      const { start, end } = parsePeriod(req.query);
      const { data: activities, error } = await schema(req).from('activities')
        .select('id, name, pool_amount, activity_drivers(cost_object, units)')
        .eq('tenant_id', req.tenantId)
        .gte('period_start', start)
        .lte('period_end', end)
        .order('name');
      if (error) throw error;

      const input = (activities || []).map((row) => ({
        id: row.id,
        name: row.name,
        poolAmount: Number(row.pool_amount),
        drivers: (row.activity_drivers || []).map((driver) => ({ costObject: driver.cost_object, units: Number(driver.units) })),
      }));
      res.json({ period: { start, end }, ...computeAbc(input) });
    } catch (error) {
      sendError(res, error);
    }
  });
};
