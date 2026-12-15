// Accounts payable fraud signal scan: scores open/recent bills for fraud patterns (vendor bank changes
// right before a large payment, amounts just under an approval threshold, a new vendor's unusually large
// first invoice, split invoices, made-up-looking invoice numbers) and lets a person clear or escalate each
// flagged bill. Deterministic rules only, no AI/LLM calls — the rules live in ./ap-fraud-calc.js.
// Vendor/employee address matches (a possible fake-vendor signal) are a separate, owner/admin-only route.
const calc = require('./ap-fraud-calc');

const MAX_ROWS = 5000;
const DEFAULT_LOOKBACK_DAYS = 180;
const DECISIONS = ['cleared', 'escalated'];
const DAY_MS = 86400000;

module.exports = function registerApFraud(app, { sendError, UUID }) {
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

  // ---------- loading from the database ----------

  const loadBills = async (req, lookbackDays) => {
    const since = new Date(Date.now() - lookbackDays * DAY_MS).toISOString().slice(0, 10);
    const { data, error } = await schema(req).from('bills')
      .select('id, vendor_id, vendor_ref, amount, bill_date, status, vendor:vendors(name)')
      .eq('tenant_id', req.tenantId)
      .neq('status', 'void')
      .gte('bill_date', since)
      .order('bill_date', { ascending: false })
      .limit(MAX_ROWS);
    if (error) throw error;
    return (data || []).map((row) => ({
      id: row.id,
      vendorId: row.vendor_id,
      vendorName: row.vendor?.name || null,
      invoiceNumber: row.vendor_ref,
      amount: Number(row.amount),
      date: row.bill_date,
    }));
  };

  const loadBankChanges = async (req, lookbackDays) => {
    const since = new Date(Date.now() - (lookbackDays + 31) * DAY_MS).toISOString();
    const { data, error } = await schema(req).from('sod_activity')
      .select('record_id, created_at')
      .eq('tenant_id', req.tenantId)
      .eq('duty', 'change_vendor_bank')
      .gte('created_at', since)
      .limit(MAX_ROWS);
    if (error) throw error;
    return (data || []).map((row) => ({ vendorId: row.record_id, date: String(row.created_at).slice(0, 10) }));
  };

  const loadThresholds = async (req) => {
    const { data, error } = await schema(req).from('ap_approval_rules')
      .select('vendor_id, min_amount, is_active')
      .eq('tenant_id', req.tenantId)
      .eq('is_active', true)
      .limit(MAX_ROWS);
    if (error) throw error;
    return (data || []).map((row) => ({ vendorId: row.vendor_id, minAmount: Number(row.min_amount) }));
  };

  const loadReviews = async (req) => {
    const { data, error } = await schema(req).from('ap_fraud_reviews').select('*')
      .eq('tenant_id', req.tenantId)
      .order('created_at', { ascending: false })
      .limit(MAX_ROWS);
    if (error) throw error;
    return data || [];
  };

  const scanOptions = (body) => ({
    bankChange: {
      windowDays: wholeNumber(body.bank_change_window_days, 'bank_change_window_days', 0, 365, 30),
      largeAmount: Number.isFinite(Number(body.large_amount)) && Number(body.large_amount) >= 0 ? Number(body.large_amount) : 0,
    },
    nearThreshold: { marginPct: wholeNumber(body.near_threshold_margin_pct, 'near_threshold_margin_pct', 0, 100, 10) },
    newVendor: { multiplier: Number(body.new_vendor_multiplier) > 0 ? Number(body.new_vendor_multiplier) : 3 },
    splitInvoices: { windowDays: wholeNumber(body.split_window_days, 'split_window_days', 0, 60, 3), minCount: wholeNumber(body.split_min_count, 'split_min_count', 2, 20, 2) },
    sequentialNumbers: { windowDays: wholeNumber(body.sequence_window_days, 'sequence_window_days', 0, 90, 14), minCount: wholeNumber(body.sequence_min_count, 'sequence_min_count', 2, 20, 3) },
  });

  // ---------- routes ----------

  app.post('/ap/fraud-scan', async (req, res) => {
    try {
      const body = req.body || {};
      const lookbackDays = wholeNumber(body.lookback_days, 'lookback_days', 1, 3650, DEFAULT_LOOKBACK_DAYS);
      const given = rowsFromBody(body.bills, 'bills');
      const options = scanOptions(body);

      const [bills, bankChanges, thresholds] = given
        ? [
          given.map((row) => ({
            id: row?.id, vendorId: row?.vendor_id, vendorName: row?.vendor_name ?? null,
            invoiceNumber: row?.invoice_number, amount: row?.amount, date: row?.date,
          })),
          (rowsFromBody(body.bank_changes, 'bank_changes') || []).map((row) => ({ vendorId: row?.vendor_id, date: row?.date })),
          (rowsFromBody(body.thresholds, 'thresholds') || []).map((row) => ({ vendorId: row?.vendor_id ?? null, minAmount: row?.min_amount })),
        ]
        : await Promise.all([loadBills(req, lookbackDays), loadBankChanges(req, lookbackDays), loadThresholds(req)]);

      const result = calc.scanBills(bills, { bankChanges, thresholds, options });
      const reviews = await loadReviews(req);
      const reviewByBill = new Map(reviews.map((review) => [review.bill_id, review]));
      const flagged = result.flagged
        .map((item) => ({ ...item, review: reviewByBill.get(item.id) || null }))
        .filter((item) => body.include_cleared === true || item.review?.decision !== 'cleared');

      res.json({
        source: given ? 'request' : 'accounting.bills',
        checked: result.checked,
        hidden_cleared: result.flagged.length - flagged.length,
        flagged,
        skipped: result.skipped,
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/ap/fraud-reviews', async (req, res) => {
    try {
      const { decision } = req.query;
      if (decision !== undefined && !DECISIONS.includes(decision)) throw badRequest('Decision must be cleared or escalated');
      const rows = await loadReviews(req);
      res.json(decision ? rows.filter((row) => row.decision === decision) : rows);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Save (or change) the decision on a flagged bill: cleared = reviewed and fine, escalated = needs action
  app.post('/ap/fraud-reviews', async (req, res) => {
    try {
      const { bill_id: billId, decision, score, rules, note } = req.body || {};
      if (!UUID.test(billId || '')) throw badRequest('bill_id is required');
      if (!DECISIONS.includes(decision)) throw badRequest('Decision must be cleared or escalated');
      const points = score === undefined || score === null ? null : Number(score);
      if (points !== null && (!Number.isInteger(points) || points < 0 || points > 100)) throw badRequest('Score must be a whole number from 0 to 100');
      const ruleList = rules === undefined || rules === null ? null : rules;
      if (ruleList !== null && (!Array.isArray(ruleList) || ruleList.some((r) => typeof r !== 'string'))) throw badRequest('rules must be a list of text');
      if (note !== undefined && note !== null && (typeof note !== 'string' || note.length > 2000)) throw badRequest('Note must be text up to 2000 characters');

      const { data, error } = await schema(req).from('ap_fraud_reviews')
        .upsert([{
          tenant_id: req.tenantId,
          bill_id: billId,
          decision,
          score: points,
          rules: ruleList,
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

  app.delete('/ap/fraud-reviews/:id', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Invalid review id');
      const { data, error } = await schema(req).from('ap_fraud_reviews')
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

  // Vendor addresses that match a current employee's home address: owners and admins only. The
  // security-definer function itself enforces that (42501 for anyone else, see migration 6346), the
  // same pattern as hr.pay_equity_source — this route does not duplicate the role check.
  app.get('/ap/fraud-employee-matches', async (req, res) => {
    try {
      const { data, error } = await schema(req).rpc('ap_fraud_employee_matches', { p_tenant: req.tenantId });
      if (error) throw error;
      res.json({ matches: data || [] });
    } catch (error) {
      sendError(res, error);
    }
  });
};
