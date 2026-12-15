// Collections dunning ladder routes: a configurable ladder of steps (reminder, call, hold the
// account, send to an agency), each firing at a tenant-set number of days overdue, plus an
// aging-bucketed work queue for collectors. Builds on migration 6220's AR credit work: it reuses
// accounting.collection_action_log for the history (tagging auto-written rows with source='auto'
// and the step that caused them) instead of creating a parallel log, and reuses ar-credit-calc's
// risk-ranked collections queue for the work queue, only adding the aging buckets on top.
// The ladder rules themselves live in ./ar-dunning-calc.js; this file validates input and talks
// to the database. No AI anywhere, and this never sends an email or letter — it only writes the
// rendered text into the action log for someone (or another system) to send.
const { buildCollectionsQueue } = require('./ar-credit-calc');
const { STEP_ACTIONS, MAX_TITLE, MAX_TEMPLATE, stepForDays, logActionFor, renderTemplate, bucketQueue } = require('./ar-dunning-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const PAGE = 1000;
const MAX_PAGES = 50;

const shiftDate = (date, days) => new Date(Date.parse(date) - days * 86400000).toISOString().slice(0, 10);
const todayIso = () => new Date().toISOString().slice(0, 10);

module.exports = function registerArDunning(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('accounting');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const requireUuid = (value, label) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${label}`);
    return value;
  };

  const parseAsOf = (value) => {
    if (value === undefined || value === '') return todayIso();
    if (!DATE.test(String(value)) || Number.isNaN(Date.parse(value))) throw badRequest('as_of must be YYYY-MM-DD');
    return String(value);
  };

  const fetchAll = async (makeQuery) => {
    const rows = [];
    for (let page = 0; page < MAX_PAGES; page += 1) {
      const { data, error } = await makeQuery().range(page * PAGE, page * PAGE + PAGE - 1);
      if (error) throw error;
      rows.push(...(data || []));
      if (!data || data.length < PAGE) break;
    }
    return rows;
  };

  const toStep = (row) => ({
    id: row.id,
    stepOrder: row.step_order,
    daysOverdue: row.days_overdue,
    action: row.action,
    title: row.title,
    letterTemplate: row.letter_template,
    active: row.active,
  });

  const loadSteps = (req, { activeOnly } = {}) => fetchAll(() => {
    let query = schema(req).from('dunning_steps').select('*').eq('tenant_id', req.tenantId).order('step_order');
    if (activeOnly) query = query.eq('active', true);
    return query;
  });

  const validateStepBody = (body, { partial } = {}) => {
    const { step_order: stepOrder, days_overdue: daysOverdue, action, title, letter_template: letterTemplate, active } = body || {};
    const out = {};
    if (stepOrder !== undefined) {
      if (!Number.isInteger(stepOrder) || stepOrder < 1) throw badRequest('step_order must be a positive whole number');
      out.step_order = stepOrder;
    } else if (!partial) throw badRequest('step_order is required');
    if (daysOverdue !== undefined) {
      if (!Number.isInteger(daysOverdue) || daysOverdue < 0) throw badRequest('days_overdue must be zero or a positive whole number');
      out.days_overdue = daysOverdue;
    } else if (!partial) throw badRequest('days_overdue is required');
    if (action !== undefined) {
      if (!STEP_ACTIONS.includes(action)) throw badRequest(`action must be one of: ${STEP_ACTIONS.join(', ')}`);
      out.action = action;
    } else if (!partial) throw badRequest('action is required');
    if (title !== undefined) {
      if (typeof title !== 'string' || !title.trim() || title.trim().length > MAX_TITLE) throw badRequest(`title is required, up to ${MAX_TITLE} characters`);
      out.title = title.trim();
    } else if (!partial) throw badRequest('title is required');
    if (letterTemplate !== undefined) {
      if (letterTemplate !== null && (typeof letterTemplate !== 'string' || letterTemplate.length > MAX_TEMPLATE)) throw badRequest(`letter_template must be text up to ${MAX_TEMPLATE} characters`);
      out.letter_template = letterTemplate || null;
    }
    if (active !== undefined) {
      if (typeof active !== 'boolean') throw badRequest('active must be true or false');
      out.active = active;
    }
    return out;
  };

  app.get('/ar/dunning/steps', async (req, res) => {
    try {
      res.json((await loadSteps(req)).map((row) => ({ ...toStep(row), id: row.id })));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/ar/dunning/steps', async (req, res) => {
    try {
      const values = validateStepBody(req.body);
      const { data, error } = await schema(req).from('dunning_steps')
        .insert([{ tenant_id: req.tenantId, active: true, ...values }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/ar/dunning/steps/:id', async (req, res) => {
    try {
      const id = requireUuid(req.params.id, 'step id');
      const values = validateStepBody(req.body, { partial: true });
      if (!Object.keys(values).length) throw badRequest('Nothing to update');
      const { data, error } = await schema(req).from('dunning_steps')
        .update({ ...values, updated_by: req.userId, updated_at: new Date().toISOString() })
        .eq('tenant_id', req.tenantId)
        .eq('id', id)
        .select();
      if (error) throw error;
      if (!data.length) throw notFound('Step not found');
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/ar/dunning/steps/:id', async (req, res) => {
    try {
      const id = requireUuid(req.params.id, 'step id');
      const { data, error } = await schema(req).from('dunning_steps')
        .delete()
        .eq('tenant_id', req.tenantId)
        .eq('id', id)
        .select();
      if (error) throw error;
      if (!data.length) throw notFound('Step not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // Open, undisputed, overdue invoices with the customer's name attached
  const loadOverdueInvoices = (req, asOf) => fetchAll(() => schema(req).from('invoices')
    .select('id, invoice_number, customer_id, due_date, invoice_date, status, base_amount, base_settled, customers(name, credit_limit)')
    .eq('tenant_id', req.tenantId)
    .not('customer_id', 'is', null)
    .in('status', ['sent', 'partial'])
    .lt('due_date', asOf)
    .order('due_date'));

  const loadOpenDisputeInvoiceIds = async (req) => {
    const rows = await fetchAll(() => schema(req).from('invoice_disputes').select('invoice_id, status')
      .eq('tenant_id', req.tenantId).in('status', ['open', 'investigating']));
    return new Set(rows.map((row) => row.invoice_id));
  };

  // Most recent saved credit-score snapshot per customer, for the queue's risk ranking
  const loadLatestScores = async (req) => {
    const rows = await fetchAll(() => schema(req).from('credit_score_snapshots').select('customer_id, score, band, as_of, created_at')
      .eq('tenant_id', req.tenantId).order('as_of', { ascending: false }).order('created_at', { ascending: false }));
    const latest = new Map();
    rows.forEach((row) => { if (!latest.has(row.customer_id)) latest.set(row.customer_id, row); });
    return latest;
  };

  const toOverdueInvoice = (row, today) => {
    const amount = Number(row.base_amount) || 0;
    const balance = Math.max(0, amount - (Number(row.base_settled) || 0));
    const days = Math.floor((Date.parse(today) - Date.parse(row.due_date)) / 86400000);
    return {
      id: row.id,
      invoiceNumber: row.invoice_number,
      customerId: row.customer_id,
      customerName: row.customers?.name || null,
      creditLimit: row.customers?.credit_limit === null || row.customers?.credit_limit === undefined ? null : Number(row.customers.credit_limit),
      dueDate: row.due_date,
      balance: Math.round(balance * 100) / 100,
      disputed: false,
      daysOverdue: days,
    };
  };

  const loadCollectionsLedger = async (req, asOf) => {
    const [rows, disputedIds, scores] = await Promise.all([loadOverdueInvoices(req, asOf), loadOpenDisputeInvoiceIds(req), loadLatestScores(req)]);
    const invoices = rows
      .map((row) => toOverdueInvoice(row, asOf))
      .map((invoice) => ({ ...invoice, disputed: disputedIds.has(invoice.id) }))
      .filter((invoice) => invoice.balance > 0.004 && !invoice.disputed);
    return { invoices, scores };
  };

  app.get('/ar/dunning/queue', async (req, res) => {
    try {
      const asOf = parseAsOf(req.query.as_of);
      const { invoices, scores } = await loadCollectionsLedger(req, asOf);
      const steps = (await loadSteps(req, { activeOnly: true })).map(toStep);

      const customers = invoices.reduce((map, invoice) => {
        if (map.has(invoice.customerId)) return map;
        const snapshot = scores.get(invoice.customerId);
        map.set(invoice.customerId, {
          customerId: invoice.customerId, name: invoice.customerName, creditLimit: invoice.creditLimit,
          score: snapshot ? snapshot.score : null, band: snapshot ? snapshot.band : null, openBalance: null,
        });
        return map;
      }, new Map());

      const queue = buildCollectionsQueue({ asOf, customers: [...customers.values()], invoices });
      const items = queue.items.map((item) => {
        const step = stepForDays(steps, item.daysOverdue);
        return { ...item, currentStep: step ? { id: step.id, title: step.title, action: step.action } : null };
      });
      res.json({ asOf, ...bucketQueue(items) });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Advance every overdue invoice through the ladder: find the furthest-along step each one has
  // reached and, the first time it reaches that step, write one collection_action_log row for it.
  // Calling this again later (e.g. from a daily job) only logs newly-reached steps - never the same
  // step twice for the same invoice, thanks to collection_action_log_one_per_step.
  app.post('/ar/dunning/run', async (req, res) => {
    try {
      const asOf = parseAsOf((req.body || {}).as_of);
      const steps = (await loadSteps(req, { activeOnly: true })).map(toStep);
      if (!steps.length) return res.json({ asOf, advanced: [], checked: 0 });

      const { invoices } = await loadCollectionsLedger(req, asOf);
      const due = invoices
        .map((invoice) => ({ invoice, step: stepForDays(steps, invoice.daysOverdue) }))
        .filter((entry) => entry.step);
      if (!due.length) return res.json({ asOf, advanced: [], checked: invoices.length });

      const alreadyLogged = await fetchAll(() => schema(req).from('collection_action_log')
        .select('invoice_id, dunning_step_id')
        .eq('tenant_id', req.tenantId)
        .in('dunning_step_id', [...new Set(due.map((entry) => entry.step.id))]));
      const seen = new Set(alreadyLogged.map((row) => `${row.invoice_id}:${row.dunning_step_id}`));

      const toInsert = due
        .filter((entry) => !seen.has(`${entry.invoice.id}:${entry.step.id}`))
        .map((entry) => ({
          tenant_id: req.tenantId,
          invoice_id: entry.invoice.id,
          customer_id: entry.invoice.customerId,
          action: logActionFor(entry.step),
          suggested_action: logActionFor(entry.step),
          value_at_risk: entry.invoice.balance,
          note: renderTemplate(entry.step.letterTemplate, {
            customerName: entry.invoice.customerName, invoiceNumber: entry.invoice.invoiceNumber,
            dueDate: entry.invoice.dueDate, daysOverdue: entry.invoice.daysOverdue, balance: entry.invoice.balance,
          }) || null,
          source: 'auto',
          dunning_step_id: entry.step.id,
        }));

      if (!toInsert.length) return res.json({ asOf, advanced: [], checked: invoices.length });
      const { data, error } = await schema(req).from('collection_action_log').insert(toInsert).select();
      if (error) throw error;
      res.status(201).json({ asOf, advanced: data, checked: invoices.length });
    } catch (error) {
      sendError(res, error);
    }
  });
};
