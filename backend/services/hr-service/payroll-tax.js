// Payroll tax compliance: the obligations checklist for the company's country (reusing the country
// packs from migration 957), the filing calendar with status and due dates, and recording what has
// been submitted and paid. Database policies restrict all of it to owners, admins, and accountants
// with payroll access turned on (hr.can_run_payroll) — the same rule pay runs and liabilities use.
// Needs the service middleware to set req.tenantId and req.db, as hr-service does.
const calc = require('./payroll-tax-calc');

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

  // The country's obligations (withholding, social security, indirect tax, corporate tax) and how
  // often each is filed. ?country=XX overrides the company's own country, to preview another one.
  app.get('/payroll-tax/checklist', async (req, res) => {
    try {
      const country = typeof req.query.country === 'string' && req.query.country.trim() ? req.query.country.trim() : null;
      res.json(await call(req, 'tax_filing_checklist', { p_country: country }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // The filing calendar: every filing not yet accepted/paid, plus anything due in the last year, with
  // status, days until due and whether it is overdue.
  app.get('/payroll-tax/filings', async (req, res) => {
    try {
      const filings = await call(req, 'tax_filings_upcoming', {});
      res.json(calc.sortFilings(Array.isArray(filings) ? filings : []));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Add a filing obligation to the calendar
  app.post('/payroll-tax/filings', async (req, res) => {
    try {
      const body = req.body || {};
      const result = await call(req, 'tax_filing_create', {
        p_jurisdiction: calc.jurisdiction(body.jurisdiction),
        p_period: calc.period(body.period),
        p_tax_type: calc.taxType(body.tax_type),
        p_due_date: calc.date(body.due_date, 'Enter the due date'),
        p_amount_due: calc.amount(body.amount_due, 'amount due'),
        p_notes: calc.optionalText(body.notes, 5000)
      });
      res.status(201).json(result);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Mark a filing submitted: a filing reference is required, an evidence link is optional
  app.post('/payroll-tax/filings/:id/submit', async (req, res) => {
    try {
      const body = req.body || {};
      const reference = calc.optionalText(body.filing_reference, 500);
      if (!reference) throw calc.badRequest('Enter the filing reference');
      const result = await call(req, 'tax_filing_submit', {
        p_filing_id: uuid(req.params.id, 'Filing not found'),
        p_filing_reference: reference,
        p_evidence_url: calc.evidenceUrl(body.evidence_url),
        p_notes: calc.optionalText(body.notes, 5000)
      });
      res.json(result);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Record the remittance: what was actually paid to the tax authority, and when
  app.post('/payroll-tax/filings/:id/pay', async (req, res) => {
    try {
      const body = req.body || {};
      const result = await call(req, 'tax_filing_record_payment', {
        p_filing_id: uuid(req.params.id, 'Filing not found'),
        p_amount_paid: calc.amount(body.amount_paid, 'amount paid', { required: true }),
        p_paid_date: body.paid_date ? calc.date(body.paid_date, 'Enter a valid payment date') : new Date().toISOString().slice(0, 10),
        p_confirmation_number: calc.optionalText(body.confirmation_number, 200),
        p_notes: calc.optionalText(body.notes, 5000)
      });
      res.json(result);
    } catch (error) {
      sendError(res, error);
    }
  });

  // The checklist steps someone has ticked off for one filing
  app.get('/payroll-tax/filings/:id/checklist', async (req, res) => {
    try {
      res.json(await call(req, 'filing_checklist_ticks', { p_filing_id: uuid(req.params.id, 'Filing not found') }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Tick (or untick) one checklist step, named by the group (e.g. "payroll_income_tax") and the step text
  app.post('/payroll-tax/filings/:id/checklist', async (req, res) => {
    try {
      const body = req.body || {};
      const group = calc.optionalText(body.group, 80);
      const step = calc.optionalText(body.step, 300);
      if (!group || !step) throw calc.badRequest('Missing checklist step');
      res.json(await call(req, 'filing_checklist_tick', {
        p_filing_id: uuid(req.params.id, 'Filing not found'),
        p_group: group,
        p_step: step,
        p_done: Boolean(body.done)
      }));
    } catch (error) {
      sendError(res, error);
    }
  });
};
