// Spend analysis (procurement gap register, HIGH priority, migration 6366).
// Deterministic reporting over accounting.bills / accounting.vendors / accounting.accounts and,
// where a tenant has one, procure.catalogues -- no AI/ML, no new tables, nothing cached.

const DATE = /^\d{4}-\d{2}-\d{2}$/;

class SpendError extends Error {
  constructor(message, status = 400) {
    super(message);
    this.status = status;
  }
}

function dateRange(req) {
  const from = String(req.query.from || '');
  const to = String(req.query.to || '');
  if (!DATE.test(from) || !DATE.test(to)) {
    throw new SpendError('Give a from and to date (YYYY-MM-DD)');
  }
  if (from > to) throw new SpendError('The from date must not be after the to date');
  return { from, to };
}

function positiveInt(value, fallback) {
  const n = Number(value);
  if (value === undefined || value === null || value === '') return fallback;
  if (!Number.isInteger(n) || n < 1) throw new SpendError('That number is not valid');
  return n;
}

module.exports = function spendAnalysis(app, { ledger, sendError }) {
  const rpc = async (req, fn, params) => {
    const { data, error } = await ledger(req).rpc(fn, { p_tenant: req.tenantId, ...params });
    if (error) throw error;
    return data;
  };

  // Spend by vendor, by category (chart-of-accounts) and by cost centre, over a period.
  app.get('/spend-analysis/summary', async (req, res) => {
    try {
      const { from, to } = dateRange(req);
      const data = await rpc(req, 'spend_summary', { p_from: from, p_to: to });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // What share of spend sits with the top N vendors.
  app.get('/spend-analysis/vendor-concentration', async (req, res) => {
    try {
      const { from, to } = dateRange(req);
      const topN = positiveInt(req.query.top, 5);
      const data = await rpc(req, 'spend_vendor_concentration', { p_from: from, p_to: to, p_top_n: topN });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Purchases made outside the approved vendor for their category, where one exists.
  app.get('/spend-analysis/maverick', async (req, res) => {
    try {
      const { from, to } = dateRange(req);
      const data = await rpc(req, 'spend_maverick', { p_from: from, p_to: to });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Categories split across several vendors -- candidates for consolidating onto fewer suppliers.
  app.get('/spend-analysis/savings-opportunities', async (req, res) => {
    try {
      const { from, to } = dateRange(req);
      const minVendors = positiveInt(req.query.min_vendors, 3);
      if (minVendors < 2) throw new SpendError('Choose at least two vendors');
      const data = await rpc(req, 'spend_savings_opportunities', { p_from: from, p_to: to, p_min_vendors: minVendors });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });
};

module.exports.SpendError = SpendError;
module.exports.dateRange = dateRange;
module.exports.positiveInt = positiveInt;
