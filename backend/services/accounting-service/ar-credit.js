// Accounts receivable credit routes: a rule-based credit score per customer, a ranked collections queue
// of overdue invoices, saved score snapshots and a log of collection actions.
// The scoring rules live in ./ar-credit-calc.js; this file only validates input and talks to the database.
// Reads the real accounting.customers, accounting.invoices and accounting.invoice_disputes tables.
const { scoreCustomer, buildCollectionsQueue, ACTIONS } = require('./ar-credit-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const PAGE = 1000;
const MAX_PAGES = 50;
const HISTORY_DAYS = 730;
const DISPUTE_DAYS = 365;
const OPEN_DISPUTE = ['open', 'investigating'];
const LOGGED_ACTIONS = [...ACTIONS, 'resolve_dispute', 'other'];
const MAX_NOTE = 2000;

const shiftDate = (date, days) => new Date(Date.parse(date) - days * 86400000).toISOString().slice(0, 10);
const todayIso = () => new Date().toISOString().slice(0, 10);

module.exports = function registerArCredit(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('accounting');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const parseAsOf = (value) => {
    if (value === undefined || value === '') return todayIso();
    if (!DATE.test(String(value)) || Number.isNaN(Date.parse(value))) throw badRequest('as_of must be YYYY-MM-DD');
    return String(value);
  };

  const requireUuid = (value, label) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${label}`);
    return value;
  };

  // Supabase caps each answer, so read in pages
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

  // Open invoices plus anything from the last two years, in the company's own currency
  const loadInvoices = (req, asOf, customerId) => fetchAll(() => {
    let query = schema(req).from('invoices')
      .select('id, customer_id, invoice_number, invoice_date, due_date, status, base_amount, base_settled, paid_at')
      .eq('tenant_id', req.tenantId)
      .not('customer_id', 'is', null)
      .in('status', ['sent', 'partial', 'paid'])
      .or(`status.in.(sent,partial),invoice_date.gte.${shiftDate(asOf, HISTORY_DAYS)}`)
      .order('id');
    if (customerId) query = query.eq('customer_id', customerId);
    return query;
  });

  const loadDisputes = (req) => fetchAll(() => schema(req).from('invoice_disputes')
    .select('invoice_id, status, raised_on')
    .eq('tenant_id', req.tenantId)
    .order('invoice_id'));

  const loadCustomers = (req, customerId) => fetchAll(() => {
    let query = schema(req).from('customers').select('id, name, credit_limit').eq('tenant_id', req.tenantId).order('name');
    if (customerId) query = query.eq('id', customerId);
    return query;
  });

  const toCalcInvoice = (row, disputedIds) => {
    const amount = Number(row.base_amount) || 0;
    return {
      id: row.id,
      invoiceNumber: row.invoice_number,
      customerId: row.customer_id,
      invoiceDate: row.invoice_date,
      dueDate: row.due_date || row.invoice_date,
      paidAt: row.paid_at,
      status: row.status,
      amount,
      balance: row.status === 'paid' ? 0 : Math.max(0, amount - (Number(row.base_settled) || 0)),
      disputed: disputedIds.has(row.id),
    };
  };

  // Everything the rules need, grouped by customer
  const loadLedger = async (req, asOf, customerId) => {
    const [customers, invoiceRows, disputes] = await Promise.all([
      loadCustomers(req, customerId), loadInvoices(req, asOf, customerId), loadDisputes(req),
    ]);
    const disputedIds = new Set(disputes.filter((d) => OPEN_DISPUTE.includes(d.status)).map((d) => d.invoice_id));
    const invoices = invoiceRows.map((row) => toCalcInvoice(row, disputedIds));
    const customerOf = new Map(invoices.map((invoice) => [invoice.id, invoice.customerId]));
    const since = shiftDate(asOf, DISPUTE_DAYS);
    const disputeCounts = new Map();
    disputes.filter((d) => OPEN_DISPUTE.includes(d.status) || (d.raised_on && d.raised_on >= since)).forEach((d) => {
      const owner = customerOf.get(d.invoice_id);
      if (owner) disputeCounts.set(owner, (disputeCounts.get(owner) || 0) + 1);
    });
    return { customers, invoices, disputeCounts };
  };

  const scoreAll = ({ customers, invoices, disputeCounts }, asOf) => {
    const byCustomer = new Map();
    invoices.forEach((invoice) => {
      if (!byCustomer.has(invoice.customerId)) byCustomer.set(invoice.customerId, []);
      byCustomer.get(invoice.customerId).push(invoice);
    });
    return customers.map((customer) => ({
      customerId: customer.id,
      name: customer.name,
      creditLimit: customer.credit_limit === null ? null : Number(customer.credit_limit),
      ...scoreCustomer({
        asOf,
        creditLimit: customer.credit_limit,
        invoices: byCustomer.get(customer.id) || [],
        disputeCount: disputeCounts.get(customer.id) || 0,
      }),
    }));
  };

  const scoreOne = async (req, customerId, asOf) => {
    const ledger = await loadLedger(req, asOf, customerId);
    if (!ledger.customers.length) throw notFound('Customer not found');
    return scoreAll(ledger, asOf)[0];
  };

  app.get('/ar/credit-scores', async (req, res) => {
    try {
      const asOf = parseAsOf(req.query.as_of);
      const band = req.query.band ? String(req.query.band).toUpperCase() : null;
      if (band && !['A', 'B', 'C', 'D', 'E'].includes(band)) throw badRequest('band must be A, B, C, D or E');
      const scores = scoreAll(await loadLedger(req, asOf), asOf)
        .filter((row) => !band || row.band === band)
        .sort((a, b) => a.score - b.score || String(a.name).localeCompare(String(b.name)));
      res.json({ asOf, customers: scores });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/ar/credit-scores/:customerId', async (req, res) => {
    try {
      const customerId = requireUuid(req.params.customerId, 'customer id');
      const asOf = parseAsOf(req.query.as_of);
      res.json({ asOf, ...(await scoreOne(req, customerId, asOf)) });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/ar/credit-scores/:customerId/snapshots', async (req, res) => {
    try {
      const customerId = requireUuid(req.params.customerId, 'customer id');
      const { data, error } = await schema(req).from('credit_score_snapshots').select('*')
        .eq('tenant_id', req.tenantId)
        .eq('customer_id', customerId)
        .order('as_of', { ascending: false })
        .order('created_at', { ascending: false })
        .limit(100);
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Save today's score (worked out again on the server, never taken from the request)
  app.post('/ar/credit-scores/:customerId/snapshots', async (req, res) => {
    try {
      const customerId = requireUuid(req.params.customerId, 'customer id');
      const { as_of: asOfInput, note } = req.body || {};
      if (note !== undefined && note !== null && typeof note !== 'string') throw badRequest('Note must be text');
      const asOf = parseAsOf(asOfInput);
      const result = await scoreOne(req, customerId, asOf);

      const { data, error } = await schema(req).from('credit_score_snapshots')
        .insert([{
          tenant_id: req.tenantId,
          customer_id: customerId,
          as_of: asOf,
          score: result.score,
          band: result.band,
          suggested_limit: result.suggestedLimit,
          reasons: result.reasons,
          metrics: result.metrics,
          note: note ? note.trim().slice(0, MAX_NOTE) : null,
        }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/ar/collections-queue', async (req, res) => {
    try {
      const asOf = parseAsOf(req.query.as_of);
      const limit = req.query.limit === undefined ? 200 : Number(req.query.limit);
      if (!Number.isInteger(limit) || limit < 1 || limit > 1000) throw badRequest('limit must be a whole number from 1 to 1000');

      const ledger = await loadLedger(req, asOf);
      const scores = scoreAll(ledger, asOf).map((row) => ({
        customerId: row.customerId,
        name: row.name,
        score: row.score,
        band: row.band,
        creditLimit: row.creditLimit,
        openBalance: row.metrics.openBalance,
      }));
      const open = ledger.invoices.filter((invoice) => invoice.status !== 'paid' && invoice.balance > 0);
      const queue = buildCollectionsQueue({ asOf, customers: scores, invoices: open });
      res.json({ asOf, ...queue, items: queue.items.slice(0, limit) });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/ar/collection-actions', async (req, res) => {
    try {
      const { invoice_id: invoiceId, customer_id: customerId } = req.query;
      let query = schema(req).from('collection_action_log').select('*')
        .eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: false })
        .limit(500);
      if (invoiceId !== undefined) query = query.eq('invoice_id', requireUuid(invoiceId, 'invoice id'));
      if (customerId !== undefined) query = query.eq('customer_id', requireUuid(customerId, 'customer id'));
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/ar/collection-actions', async (req, res) => {
    try {
      const { invoice_id: invoiceId, action, suggested_action: suggested, value_at_risk: valueAtRisk, note, next_date: nextDate } = req.body || {};
      requireUuid(invoiceId, 'invoice id');
      if (!LOGGED_ACTIONS.includes(action)) throw badRequest(`Action must be one of: ${LOGGED_ACTIONS.join(', ')}`);
      if (suggested !== undefined && suggested !== null && !LOGGED_ACTIONS.slice(0, -1).includes(suggested)) throw badRequest('Unknown suggested action');
      if (note !== undefined && note !== null && typeof note !== 'string') throw badRequest('Note must be text');
      if (nextDate && (!DATE.test(String(nextDate)) || Number.isNaN(Date.parse(nextDate)))) throw badRequest('next_date must be YYYY-MM-DD');
      const risk = valueAtRisk === undefined || valueAtRisk === null ? null : Number(valueAtRisk);
      if (risk !== null && (!Number.isFinite(risk) || risk < 0)) throw badRequest('value_at_risk must be zero or more');

      const { data: invoice, error: invoiceError } = await schema(req).from('invoices').select('id, customer_id')
        .eq('tenant_id', req.tenantId)
        .eq('id', invoiceId)
        .maybeSingle();
      if (invoiceError) throw invoiceError;
      if (!invoice) throw notFound('Invoice not found');

      const { data, error } = await schema(req).from('collection_action_log')
        .insert([{
          tenant_id: req.tenantId,
          invoice_id: invoice.id,
          customer_id: invoice.customer_id,
          action,
          suggested_action: suggested || null,
          value_at_risk: risk,
          note: note ? note.trim().slice(0, MAX_NOTE) : null,
          next_date: nextDate || null,
        }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });
};
