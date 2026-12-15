// Group consolidation routes: the consolidated P&L, balance sheet, cash flow and NCI statements, the
// IFRS consolidation worksheet, consolidation method per subsidiary, manual consolidation adjustments,
// and the intercompany reconciliation/open-balances views.
// All the real logic (currency translation, eliminations, acquisitions, NCI, role checks) lives in the
// accounting.consolidation_*/consolidated_*/intercompany_* database functions; this file only validates
// the shape of the input and calls them, the same way ap-checks.js, contracts.js and ar-credit.js do.
//
// Two of those functions take a group id rather than a tenant id (accounting.consolidation_build and
// accounting.group_open_intercompany), so those two routes resolve the group first with a cheap RPC
// (accounting.consolidation_group or accounting.require_group) and then call the function with that id.
// Every other function already resolves and checks the group itself from p_tenant.

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const METHODS = ['full', 'proportional', 'equity'];
const MAX_LINES = 200;

module.exports = function registerConsolidation(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('accounting');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const parseDate = (value, label) => {
    if (!DATE.test(String(value || ''))) throw badRequest(`Enter ${label} as YYYY-MM-DD`);
    return String(value);
  };

  const requireUuid = (value, label) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${label}`);
    return value;
  };

  const requireArray = (value, label, max) => {
    if (!Array.isArray(value) || value.length === 0) throw badRequest(`${label} must be a non-empty list`);
    if (value.length > max) throw badRequest(`At most ${max} ${label}`);
    return value;
  };

  // Runs a read-only accounting.* function with p_tenant plus whatever params it needs.
  const callFn = async (req, name, params = {}) => {
    const { data, error } = await schema(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw error;
    return data;
  };

  // accounting.consolidation_group(p_tenant, p_write) validates access and returns the group id; it also
  // requires p_tenant to be the group's parent company, same as the worksheet and method/adjustment routes.
  const resolveConsolidationGroup = async (req, write) => {
    const { data, error } = await schema(req).rpc('consolidation_group', { p_tenant: req.tenantId, p_write: write });
    if (error) throw error;
    return data;
  };

  // accounting.require_group(p_tenant) requires an owner/admin of every company in the group and returns
  // its id; used by the intercompany routes the same way accounting.create_intercompany already does.
  const resolveGroup = async (req) => {
    const { data, error } = await schema(req).rpc('require_group', { p_tenant: req.tenantId });
    if (error) throw error;
    return data;
  };

  app.get('/group/consolidation/overview', async (req, res) => {
    try {
      res.json(await callFn(req, 'consolidation_overview'));
    } catch (error) {
      sendError(res, error);
    }
  });

  // "Run" is the write-level view of the same worksheet consolidation_build produces: it requires manager
  // access (consolidation_group's p_write = true) rather than consolidation_worksheet's read-level check.
  // The function itself is STABLE (read-only) - there is nothing to persist, only to compute and return.
  app.post('/group/consolidation/run', async (req, res) => {
    try {
      const from = parseDate(req.body?.from, 'a start date');
      const to = parseDate(req.body?.to, 'an end date');
      const groupId = await resolveConsolidationGroup(req, true);
      const { data, error } = await schema(req).rpc('consolidation_build', { p_group: groupId, p_from: from, p_to: to });
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/group/consolidation/pl', async (req, res) => {
    try {
      const from = parseDate(req.query.from, 'a start date');
      const to = parseDate(req.query.to, 'an end date');
      res.json(await callFn(req, 'consolidated_pl', { p_from: from, p_to: to }));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/group/consolidation/bs', async (req, res) => {
    try {
      const asOf = parseDate(req.query.as_of, 'a date');
      res.json(await callFn(req, 'consolidated_bs', { p_as_of: asOf }));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/group/consolidation/cash', async (req, res) => {
    try {
      const from = parseDate(req.query.from, 'a start date');
      const to = parseDate(req.query.to, 'an end date');
      res.json(await callFn(req, 'consolidated_cash', { p_from: from, p_to: to }));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/group/consolidation/nci', async (req, res) => {
    try {
      const from = parseDate(req.query.from, 'a start date');
      const to = parseDate(req.query.to, 'an end date');
      res.json(await callFn(req, 'consolidated_nci', { p_from: from, p_to: to }));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/group/consolidation/worksheet', async (req, res) => {
    try {
      const from = parseDate(req.query.from, 'a start date');
      const to = parseDate(req.query.to, 'an end date');
      res.json(await callFn(req, 'consolidation_worksheet', { p_from: from, p_to: to }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // The database rejects anything but full/proportional/equity, and refuses to set the parent or to set
  // "full" at 50% ownership or less; this just keeps the obviously wrong method out before that round trip.
  app.post('/group/consolidation/entities/:id/method', async (req, res) => {
    try {
      const companyId = requireUuid(req.params.id, 'company id');
      const method = String(req.body?.method || '').toLowerCase().trim();
      if (!METHODS.includes(method)) throw badRequest(`method must be one of: ${METHODS.join(', ')}`);
      await callFn(req, 'consolidation_set_method', { p_company: companyId, p_method: method });
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // add_consolidation_adjustment already enforces every accounting rule (>= 2 lines, a code and a type per
  // line, non-negative amounts, exactly one of debit/credit per line, debits = credits); this only checks
  // the body has the right shape so a bad request fails fast with a clear 400 instead of a database error.
  app.post('/group/consolidation/adjustments', async (req, res) => {
    try {
      const date = parseDate(req.body?.date, 'a date');
      const memo = String(req.body?.memo || '');
      const lines = requireArray(req.body?.lines, 'lines', MAX_LINES);
      const id = await callFn(req, 'add_consolidation_adjustment', { p_date: date, p_memo: memo, p_lines: lines });
      res.status(201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/group/consolidation/intercompany/reconciliation', async (req, res) => {
    try {
      res.json(await callFn(req, 'intercompany_reconciliation'));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/group/consolidation/intercompany/open', async (req, res) => {
    try {
      const groupId = await resolveGroup(req);
      const { data, error } = await schema(req).rpc('group_open_intercompany', { p_group: groupId });
      if (error) throw error;
      res.json(data ?? []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Alongside the existing /group/intercompany (loan/charge/repayment) and /group/intercompany/:id/void
  // routes in server.js - this is the invoice-and-bill pair instead of a plain journal entry on each side.
  app.post('/group/intercompany/invoices', async (req, res) => {
    try {
      const to = requireUuid(req.body?.to_company, 'to_company');
      const date = parseDate(req.body?.entry_date, 'a date');
      const due = parseDate(req.body?.due_date, 'a due date');
      const lines = requireArray(req.body?.lines, 'lines', MAX_LINES);
      const rate = req.body?.exchange_rate === undefined || req.body?.exchange_rate === null
        ? null : Number(req.body.exchange_rate);
      if (rate !== null && (!Number.isFinite(rate) || rate <= 0)) throw badRequest('exchange_rate must be greater than zero');
      const memo = String(req.body?.memo || '');
      const id = await callFn(req, 'create_intercompany_invoice', {
        p_to: to, p_date: date, p_due: due, p_lines: lines, p_rate: rate, p_memo: memo
      });
      res.status(201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });
};
