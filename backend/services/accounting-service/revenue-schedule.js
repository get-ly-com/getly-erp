// Straight-line deferred revenue routes: create a schedule for a contract, list them, and read one back
// with its recognised and deferred balances. The maths lives in ./revenue-schedule-calc.js; this file
// only validates input and talks to the database. Schedules are not edited: a correction is a new one.
const { buildStraightLineSchedule, checkSchedule, balanceAsOf, ScheduleInputError } = require('./revenue-schedule-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const TABLE = 'straight_line_schedules';
const LIST_COLUMNS = 'id, name, contract_value, start_month, periods, created_at';

module.exports = function registerRevenueSchedules(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('revenue');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  // Form posts send numbers as strings; anything that is not a numeric string is left for the calc to reject
  const toNumber = (value) => (typeof value === 'string' && value.trim() !== '' ? Number(value) : value);

  // Turns calc input errors into 400s; anything else is left for sendError
  const asClientError = (error) => (error instanceof ScheduleInputError ? badRequest(error.message) : error);

  const parseAsOf = (value) => {
    if (value === undefined || value === '') return null;
    if (!DATE.test(value)) throw badRequest('as_of must be YYYY-MM-DD');
    return value;
  };

  app.post('/revenue-schedules', async (req, res) => {
    try {
      const { name, contract_value: contractValue, start_month: startMonth, periods } = req.body || {};
      if (!name || typeof name !== 'string' || !name.trim()) throw badRequest('Schedule name is required');

      const schedule = buildStraightLineSchedule({
        contractValue: toNumber(contractValue),
        startMonth,
        periods: toNumber(periods)
      });
      const check = checkSchedule(schedule.lines, schedule.contract_value);
      if (!check.ok) throw new Error('Schedule failed its recognised plus deferred check');

      const { data, error } = await schema(req).from(TABLE)
        .insert([{
          tenant_id: req.tenantId,
          name: name.trim(),
          contract_value: schedule.contract_value,
          start_month: schedule.start_month,
          periods: schedule.periods,
          lines: schedule.lines
        }])
        .select();
      if (error) throw error;
      res.status(201).json({ ...data[0], check });
    } catch (error) {
      sendError(res, asClientError(error));
    }
  });

  app.get('/revenue-schedules', async (req, res) => {
    try {
      const { data, error } = await schema(req).from(TABLE)
        .select(LIST_COLUMNS)
        .eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: false });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/revenue-schedules/:id', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Invalid schedule id');
      const asOf = parseAsOf(req.query.as_of);

      const { data, error } = await schema(req).from(TABLE)
        .select('*')
        .eq('tenant_id', req.tenantId)
        .eq('id', req.params.id)
        .maybeSingle();
      if (error) throw error;
      if (!data) return res.status(404).json({ error: 'Not found' });

      const check = checkSchedule(data.lines, data.contract_value);
      const balance = asOf ? balanceAsOf(data.lines, data.contract_value, asOf) : null;
      res.json({ ...data, check, balance });
    } catch (error) {
      sendError(res, asClientError(error));
    }
  });
};
