// Wage garnishment management: a garnishment order per employee (child support, tax levy, student
// loan, court order, creditor garnishment/other), with a priority so multiple simultaneous orders on
// one person are deducted in a defined order, a fixed amount or percent of take-home pay, an optional
// protected net minimum and an optional total amount owed. Deductions are computed per pay run by the
// live hr.wg8080_compute() function (see supabase/migrations/6360_wage_garnishments.sql) and recorded
// as hr.wage_garnishment_holds rows, which is also the running total paid toward each order.
//
// Database policies restrict all of it to owners, admins, and accountants with payroll access turned
// on (hr.can_run_payroll) — the same rule pay runs and payroll tax filings use. There is no viewer
// access: a garnishment order is pay-shaped data.
// Needs the service middleware to set req.tenantId and req.db, as hr-service does.
const calc = require('./garnishments-calc');

module.exports = function register(app, { sendError, UUID }) {
  const hr = (req) => req.db.schema('hr');
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const uuid = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw notFound(message);
    return value;
  };

  const call = async (req, name, params) => {
    const { data, error } = await hr(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw error;
    return data ?? { success: true };
  };

  // Every order (any status), the people who could be given one, and the last 12 pay runs — enough
  // to preview or record a garnishment against.
  app.get('/garnishments', async (req, res) => {
    try {
      res.json(await call(req, 'garnishments_overview', {}));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/garnishments', async (req, res) => {
    try {
      const fields = calc.garnishmentFields(req.body || {});
      const id = await call(req, 'garnishment_save', {
        p_data: { ...fields, employee_id: uuid(req.body?.employee_id, 'Choose a person') }
      });
      res.status(201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/garnishments/:id', async (req, res) => {
    try {
      const fields = calc.garnishmentFields(req.body || {});
      const id = await call(req, 'garnishment_save', {
        p_data: {
          ...fields,
          id: uuid(req.params.id, 'Order not found'),
          employee_id: uuid(req.body?.employee_id, 'Choose a person')
        }
      });
      res.json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Pause, resume, cancel or close an order by hand (closing normally happens automatically once the
  // total owed has been fully held back, via garnishment_record).
  app.post('/garnishments/:id/status', async (req, res) => {
    try {
      await call(req, 'garnishment_set_status', {
        p_id: uuid(req.params.id, 'Order not found'),
        p_status: calc.status(req.body?.status)
      });
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // What each active order would deduct from this pay run, in priority order, before the run is
  // approved — read-only, does not record anything.
  app.get('/pay-runs/:id/garnishments/preview', async (req, res) => {
    try {
      res.json(await call(req, 'garnishment_preview', { p_run: uuid(req.params.id, 'Pay run not found') }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Records the computed deductions as holds against each order (the running total paid toward it),
  // and marks an order done once its total owed has been fully held. Only once the run is approved.
  app.post('/pay-runs/:id/garnishments/record', async (req, res) => {
    try {
      res.json(await call(req, 'garnishment_record', { p_run: uuid(req.params.id, 'Pay run not found') }));
    } catch (error) {
      sendError(res, error);
    }
  });
};
