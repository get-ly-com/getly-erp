// Profitability analysis report routes.
// ABC costing (./abc-costing.js, migration 6100) already allocates each cost pool to a cost object
// (a customer or an item, named freely by whoever set the activity drivers up). Cost allocation
// (./cost-alloc.js, migration 6260) spreads cost between cost centres, not to customers or items,
// so it has nothing to join revenue against here. This file adds the missing piece: joining the
// ABC-allocated cost for a period against the revenue invoiced in that same period, by customer
// name or by item (line) description, with a margin percentage. No new table: everything here is
// a read from accounting.invoices and costing.activities/activity_drivers that already exist.
const { computeAbc } = require('./abc-costing-calc');
const { computeProfitability } = require('./profitability-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const REVENUE_STATUSES = ['sent', 'partial', 'paid'];

module.exports = function registerProfitability(app, { sendError }) {
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const parsePeriod = (query) => {
    const { period_start: start, period_end: end } = query;
    if (!DATE.test(start || '') || !DATE.test(end || '')) throw badRequest('period_start and period_end must be YYYY-MM-DD');
    if (end < start) throw badRequest('period_end must be on or after period_start');
    return { start, end };
  };

  // The base-currency amount an invoice is worth, same conversion used elsewhere in this service.
  const baseAmount = (invoice) => {
    const amount = Number(invoice.amount) || 0;
    const base = Number(invoice.base_amount);
    if (base) return base;
    return amount * (Number(invoice.exchange_rate) || 1);
  };

  // The base-currency value of one invoice line, converted at the invoice's exchange rate.
  const lineBase = (invoice, line) => {
    const qty = Number(line && line.quantity) || 0;
    const price = Number(line && line.unit_price) || 0;
    return qty * price * (Number(invoice.exchange_rate) || 1);
  };

  const loadInvoices = async (req, period) => {
    const { data, error } = await req.db.schema('accounting').from('invoices')
      .select('customer_name, amount, subtotal, base_amount, exchange_rate, line_items')
      .eq('tenant_id', req.tenantId)
      .in('status', REVENUE_STATUSES)
      .gte('invoice_date', period.start)
      .lte('invoice_date', period.end);
    if (error) throw error;
    return data || [];
  };

  // Revenue by customer: the subtotal (sales net of tax) of each invoice, in base currency.
  const revenueByCustomer = (invoices) => invoices
    .filter((invoice) => invoice.customer_name)
    .map((invoice) => {
      const amount = Number(invoice.amount) || 0;
      const subtotal = amount > 0 ? Number(invoice.subtotal ?? amount) : Number(invoice.subtotal) || 0;
      const base = baseAmount(invoice);
      const share = amount > 0 ? base * (subtotal / amount) : base;
      return { key: invoice.customer_name, label: invoice.customer_name.trim(), amount: share };
    });

  // Revenue by item: each line's own description, so two invoices selling the same item add up.
  const revenueByItem = (invoices) => invoices.flatMap((invoice) => {
    const lines = Array.isArray(invoice.line_items) ? invoice.line_items : [];
    return lines
      .filter((line) => line && line.description)
      .map((line) => ({ key: line.description, label: String(line.description).trim(), amount: lineBase(invoice, line) }));
  });

  // ABC's allocated cost per cost object for the period (see ./abc-costing.js /report for the same read).
  const loadAllocatedCost = async (req, period) => {
    const { data, error } = await req.db.schema('costing').from('activities')
      .select('id, name, pool_amount, activity_drivers(cost_object, units)')
      .eq('tenant_id', req.tenantId)
      .gte('period_start', period.start)
      .lte('period_end', period.end)
      .order('name');
    if (error) throw error;
    const input = (data || []).map((row) => ({
      id: row.id,
      name: row.name,
      poolAmount: Number(row.pool_amount),
      drivers: (row.activity_drivers || []).map((driver) => ({ costObject: driver.cost_object, units: Number(driver.units) })),
    }));
    const { objects, errors } = computeAbc(input);
    return { overhead: objects.map((object) => ({ key: object.costObject, label: object.costObject, amount: object.total })), errors };
  };

  // GET /profitability/report?period_start&period_end&by=customer|item (default customer)
  app.get('/profitability/report', async (req, res) => {
    try {
      const period = parsePeriod(req.query);
      const by = req.query.by === 'item' ? 'item' : 'customer';

      const [invoices, allocated] = await Promise.all([loadInvoices(req, period), loadAllocatedCost(req, period)]);
      const revenue = by === 'item' ? revenueByItem(invoices) : revenueByCustomer(invoices);
      const { rows, totals } = computeProfitability(revenue, allocated.overhead);

      res.json({ period, by, rows, totals, abcErrors: allocated.errors });
    } catch (error) {
      sendError(res, error);
    }
  });
};
