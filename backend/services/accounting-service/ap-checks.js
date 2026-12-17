// Accounts payable checks: suspected duplicate supplier invoices (with dismiss/confirm reviews) and the
// early-payment discount plan. Bills come from accounting.bills, terms from accounting.vendor_payment_terms ->
// accounting.payment_terms; either check also accepts the rows in the request body.
// The rules live in ./ap-checks-calc.js; this file only validates input and talks to the database.
const { findDuplicates, planEarlyPayments, pairKey, withFlags } = require('./ap-checks-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const MAX_ROWS = 5000;
const DEFAULT_LOOKBACK_DAYS = 365;
const DECISIONS = ['dismissed', 'confirmed'];
const DAY_MS = 86400000;
const FLAG_NOTE_MAX = 500;
const FLAGGABLE_STATUSES = ['open', 'partial'];

module.exports = function registerApChecks(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('accounting');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const wholeNumber = (value, name, min, max, fallback) => {
    if (value === undefined || value === null || value === '') return fallback;
    const n = Number(value);
    if (!Number.isInteger(n) || n < min || n > max) throw badRequest(`${name} must be a whole number from ${min} to ${max}`);
    return n;
  };

  const rowsFromBody = (rows, name) => {
    if (rows === undefined) return null;
    if (!Array.isArray(rows)) throw badRequest(`${name} must be a list`);
    if (rows.length > MAX_ROWS) throw badRequest(`At most ${MAX_ROWS} ${name} at a time`);
    return rows;
  };

  const daysBetween = (from, to) => (DATE.test(from || '') && DATE.test(to || '')
    ? Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / DAY_MS)
    : null);

  // ---------- duplicates ----------

  // The supplier's own invoice number is vendor_ref; bill_number is our internal sequence, so it is not compared.
  const loadInvoices = async (req, lookbackDays) => {
    const since = new Date(Date.now() - lookbackDays * DAY_MS).toISOString().slice(0, 10);
    const { data, error } = await schema(req).from('bills')
      .select('id, vendor_id, bill_number, vendor_ref, amount, bill_date, status')
      .eq('tenant_id', req.tenantId)
      .neq('status', 'void')
      .gte('bill_date', since)
      .order('bill_date', { ascending: false })
      .limit(MAX_ROWS);
    if (error) throw error;
    return (data || []).map((row) => ({
      id: row.id,
      supplierId: row.vendor_id,
      invoiceNumber: row.vendor_ref,
      billNumber: row.bill_number,
      amount: Number(row.amount),
      date: row.bill_date,
      status: row.status,
    }));
  };

  const loadReviews = async (req) => {
    const { data, error } = await schema(req).from('ap_duplicate_reviews').select('*')
      .eq('tenant_id', req.tenantId)
      .order('created_at', { ascending: false })
      .limit(MAX_ROWS);
    if (error) throw error;
    return data || [];
  };

  app.post('/ap/duplicate-check', async (req, res) => {
    try {
      const body = req.body || {};
      const windowDays = wholeNumber(body.window_days, 'Window days', 0, 365, 7);
      const lookbackDays = wholeNumber(body.lookback_days, 'Lookback days', 1, 3650, DEFAULT_LOOKBACK_DAYS);
      const given = rowsFromBody(body.invoices, 'invoices');

      const invoices = given
        ? given.map((row) => ({
          id: row?.id,
          supplierId: row?.supplier_id,
          invoiceNumber: row?.invoice_number,
          amount: row?.amount,
          date: row?.date,
          status: row?.status,
        }))
        : await loadInvoices(req, lookbackDays);

      const result = findDuplicates(invoices, { windowDays });
      const reviews = await loadReviews(req);
      const reviewByKey = new Map(reviews.map((review) => [review.pair_key, review]));
      const pairs = result.pairs
        .map((pair) => ({ ...pair, review: reviewByKey.get(pair.key) || null }))
        .filter((pair) => body.include_reviewed === true || pair.review?.decision !== 'dismissed');

      res.json({
        source: given ? 'request' : 'accounting.bills',
        window_days: result.windowDays,
        checked: invoices.length,
        hidden_dismissed: result.pairs.length - pairs.length,
        pairs,
        skipped: result.skipped,
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/ap/duplicate-reviews', async (req, res) => {
    try {
      const { decision } = req.query;
      if (decision !== undefined && !DECISIONS.includes(decision)) throw badRequest('Decision must be dismissed or confirmed');
      const rows = await loadReviews(req);
      res.json(decision ? rows.filter((row) => row.decision === decision) : rows);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Save (or change) the decision on a flagged pair: dismissed = not a duplicate, confirmed = real duplicate
  app.post('/ap/duplicate-reviews', async (req, res) => {
    try {
      const { invoice_a: invoiceA, invoice_b: invoiceB, decision, score, rule, note } = req.body || {};
      const a = typeof invoiceA === 'string' || typeof invoiceA === 'number' ? String(invoiceA).trim() : '';
      const b = typeof invoiceB === 'string' || typeof invoiceB === 'number' ? String(invoiceB).trim() : '';
      if (!a || !b || a.length > 200 || b.length > 200) throw badRequest('invoice_a and invoice_b are required');
      if (a === b) throw badRequest('An invoice cannot be a duplicate of itself');
      if (!DECISIONS.includes(decision)) throw badRequest('Decision must be dismissed or confirmed');
      const points = score === undefined || score === null ? null : Number(score);
      if (points !== null && (!Number.isInteger(points) || points < 0 || points > 100)) throw badRequest('Score must be a whole number from 0 to 100');
      if (note !== undefined && note !== null && (typeof note !== 'string' || note.length > 2000)) throw badRequest('Note must be text up to 2000 characters');

      const [first, second] = [a, b].sort();
      const { data, error } = await schema(req).from('ap_duplicate_reviews')
        .upsert([{
          tenant_id: req.tenantId,
          invoice_a: first,
          invoice_b: second,
          pair_key: pairKey(a, b),
          decision,
          score: points,
          rule: typeof rule === 'string' ? rule.slice(0, 60) : null,
          note: note ? note.trim() : null,
          updated_at: new Date().toISOString(),
        }], { onConflict: 'tenant_id,pair_key' })
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/ap/duplicate-reviews/:id', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Invalid review id');
      const { data, error } = await schema(req).from('ap_duplicate_reviews')
        .delete()
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .select('id');
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Review not found' });
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- early-payment discount plan ----------

  const parsePlanOptions = (source) => {
    const cash = Number(source.cash);
    if (source.cash === undefined || source.cash === '' || !Number.isFinite(cash) || cash < 0) throw badRequest('Cash must be zero or more');
    const asOf = source.as_of || new Date().toISOString().slice(0, 10);
    if (!DATE.test(asOf)) throw badRequest('as_of must be YYYY-MM-DD');
    const minAnnualRate = source.min_rate === undefined || source.min_rate === '' ? 0 : Number(source.min_rate);
    if (!Number.isFinite(minAnnualRate) || minAnnualRate < 0) throw badRequest('min_rate must be zero or more');
    const currency = source.currency === undefined || source.currency === '' ? null : String(source.currency).toUpperCase();
    if (currency !== null && !/^[A-Z]{3}$/.test(currency)) throw badRequest('currency must be a 3-letter code');
    return { cash, asOf, minAnnualRate, currency };
  };

  // Latest active term per vendor; net days fall back to the bill's own due date when the term has none.
  const loadOpenBills = async (req, currency) => {
    let query = schema(req).from('bills')
      .select('id, vendor_id, bill_number, vendor_ref, amount, amount_paid, bill_date, due_date, currency, vendor:vendors(name)')
      .eq('tenant_id', req.tenantId)
      .in('status', ['open', 'partial'])
      .order('bill_date')
      .limit(MAX_ROWS);
    if (currency) query = query.eq('currency', currency);
    const { data: billRows, error } = await query;
    if (error) throw error;

    const { data: termRows, error: termError } = await schema(req).from('vendor_payment_terms')
      .select('vendor_id, created_at, payment_term:payment_terms(discount_percent, discount_days, net_days, is_active)')
      .eq('tenant_id', req.tenantId)
      .eq('is_active', true)
      .order('created_at', { ascending: false });
    if (termError) throw termError;

    // AP automation terms (098) win over payment_terms for the discount, as in payment_run_prep (1658); they have no net days.
    const { data: apTermRows, error: apTermError } = await schema(req).from('ap_vendor_terms')
      .select('vendor_id, discount_pct, discount_days')
      .eq('tenant_id', req.tenantId);
    if (apTermError) throw apTermError;
    const apTermByVendor = new Map((apTermRows || []).map((row) => [row.vendor_id, row]));

    const termByVendor = new Map();
    (termRows || []).forEach((row) => {
      if (row.payment_term && row.payment_term.is_active !== false && !termByVendor.has(row.vendor_id)) termByVendor.set(row.vendor_id, row.payment_term);
    });

    return (billRows || [])
      .map((row) => {
        const listed = termByVendor.get(row.vendor_id);
        const ap = apTermByVendor.get(row.vendor_id);
        const term = ap && Number(ap.discount_pct) > 0
          ? { discount_percent: ap.discount_pct, discount_days: ap.discount_days, net_days: listed?.net_days }
          : listed;
        const netDays = term?.net_days ?? daysBetween(row.bill_date, row.due_date);
        return {
          id: row.id,
          billNumber: row.bill_number,
          vendorRef: row.vendor_ref,
          vendor: row.vendor?.name || null,
          currency: row.currency || null,
          amount: Math.round((Number(row.amount) - Number(row.amount_paid || 0)) * 100) / 100,
          billDate: row.bill_date,
          terms: term ? { discountPct: Number(term.discount_percent || 0), discountDays: Number(term.discount_days), netDays: Number(netDays) } : null,
        };
      })
      .filter((bill) => bill.amount > 0);
  };

  const sendPlan = (res, bills, options, source, flags) => {
    const plan = planEarlyPayments(bills, { cash: options.cash, asOf: options.asOf, minAnnualRate: options.minAnnualRate });
    const flagged = withFlags(plan.decisions, (flags || []).map((flag) => flag.bill_id));
    const extra = new Map(bills.map((bill) => [String(bill.id), bill]));
    res.json({
      source,
      currency: options.currency,
      ...plan,
      decisions: flagged.map((d) => {
        const bill = extra.get(String(d.id)) || {};
        return { ...d, billNumber: bill.billNumber ?? null, vendor: bill.vendor ?? null, currency: bill.currency ?? null };
      }),
    });
  };

  app.get('/ap/discount-plan', async (req, res) => {
    try {
      const options = parsePlanOptions(req.query || {});
      const [bills, flags] = await Promise.all([loadOpenBills(req, options.currency), loadFlags(req)]);
      sendPlan(res, bills, options, 'accounting.bills', flags);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Same plan, for bills sent in the body (what-if) or, with no bills given, the company's open bills
  app.post('/ap/discount-plan', async (req, res) => {
    try {
      const body = req.body || {};
      const options = parsePlanOptions(body);
      const given = rowsFromBody(body.bills, 'bills');
      const [bills, flags] = await Promise.all([
        given
          ? given.map((row) => ({
            id: row?.id,
            billNumber: row?.bill_number ?? null,
            vendor: row?.vendor ?? null,
            currency: row?.currency ?? null,
            amount: row?.amount,
            billDate: row?.bill_date,
            terms: row?.terms ?? (row?.discount_pct !== undefined
              ? { discountPct: row.discount_pct, discountDays: row.discount_days, netDays: row.net_days }
              : null),
          }))
          : loadOpenBills(req, options.currency),
        loadFlags(req),
      ]);
      sendPlan(res, bills, options, given ? 'request' : 'accounting.bills', flags);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- early-payment flag (one-click accountant action; never moves money) ----------
  // Flagging a bill just marks it "take the discount, pay this early" for the accountant to action in
  // the normal bill-pay flow. It has no effect on accounting.bills and makes no payment itself.

  const loadFlags = async (req) => {
    const { data, error } = await schema(req).from('ap_early_payment_flags').select('*')
      .eq('tenant_id', req.tenantId)
      .order('created_at', { ascending: false })
      .limit(MAX_ROWS);
    if (error) throw error;
    return data || [];
  };

  app.get('/ap/discount-plan/flags', async (req, res) => {
    try {
      res.json(await loadFlags(req));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/ap/discount-plan/flag', async (req, res) => {
    try {
      const { bill_id: billId, note } = req.body || {};
      if (!UUID.test(billId || '')) throw badRequest('bill_id must be a valid id');
      if (note !== undefined && note !== null && (typeof note !== 'string' || note.length > FLAG_NOTE_MAX)) {
        throw badRequest(`Note must be text up to ${FLAG_NOTE_MAX} characters`);
      }

      const { data: billRows, error: billError } = await schema(req).from('bills')
        .select('id, status')
        .eq('id', billId)
        .eq('tenant_id', req.tenantId)
        .limit(1);
      if (billError) throw billError;
      if (!billRows.length) return res.status(404).json({ error: 'Bill not found' });
      if (!FLAGGABLE_STATUSES.includes(billRows[0].status)) throw badRequest('Only open or partially paid bills can be flagged for early payment');

      const { data, error } = await schema(req).from('ap_early_payment_flags')
        .upsert([{
          tenant_id: req.tenantId,
          bill_id: billId,
          note: note ? note.trim() : null,
          updated_at: new Date().toISOString(),
        }], { onConflict: 'tenant_id,bill_id' })
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/ap/discount-plan/flag/:billId', async (req, res) => {
    try {
      if (!UUID.test(req.params.billId)) throw badRequest('Invalid bill id');
      const { data, error } = await schema(req).from('ap_early_payment_flags')
        .delete()
        .eq('bill_id', req.params.billId)
        .eq('tenant_id', req.tenantId)
        .select('id');
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Flag not found' });
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });
};
