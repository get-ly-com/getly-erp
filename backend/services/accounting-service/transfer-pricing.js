// Transfer pricing compliance routes: policies per intercompany pair (method, approved markup
// range, currency, documentation), and a check run that flags intercompany invoices priced outside
// their pair's range. Sits next to consolidation.js (group consolidation, the intercompany
// reconciliation/open-balances views) and reuses accounting.intercompany_invoices/intercompany_relationships
// from there - nothing here duplicates that infrastructure, it only adds the arm's-length check on top.
// All the rules (the markup math, matching an invoice to its pair's policy) live in
// ./transfer-pricing-calc.js; this file only validates the shape of the input and talks to the
// accounting.transfer_pricing_policies / accounting.transfer_pricing_checks tables (migration 6351).
const { METHODS, validMarkupRange, runCheckBatch } = require('./transfer-pricing-calc');

const MAX_BATCH = 200;

module.exports = function registerTransferPricing(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('accounting');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const requireUuid = (value, label) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${label}`);
    return value;
  };

  const requireAmount = (value, label) => {
    const amount = Number(value);
    if (!Number.isFinite(amount) || amount <= 0) throw badRequest(`${label} must be greater than zero`);
    return amount;
  };

  const toPolicy = (row) => ({
    id: row.id,
    fromTenant: row.from_tenant,
    toTenant: row.to_tenant,
    method: row.method,
    approvedMarkupMin: Number(row.approved_markup_min),
    approvedMarkupMax: Number(row.approved_markup_max),
    currencyCode: row.currency_code,
    functionalAnalysisNotes: row.functional_analysis_notes,
    comparableDataReference: row.comparable_data_reference,
    isActive: row.is_active,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  });

  const validatePolicyBody = (body, { partial } = {}) => {
    const {
      to_tenant: toTenant, method, approved_markup_min: min, approved_markup_max: max,
      currency_code: currency, functional_analysis_notes: notes, comparable_data_reference: comparable,
    } = body || {};
    const out = {};

    if (toTenant !== undefined) out.to_tenant = requireUuid(toTenant, 'to_tenant');
    else if (!partial) throw badRequest('to_tenant is required');

    if (method !== undefined) {
      if (!METHODS.includes(method)) throw badRequest(`method must be one of: ${METHODS.join(', ')}`);
      out.method = method;
    } else if (!partial) throw badRequest('method is required');

    const minProvided = min !== undefined;
    const maxProvided = max !== undefined;
    if (minProvided || maxProvided || !partial) {
      const minValue = minProvided ? Number(min) : undefined;
      const maxValue = maxProvided ? Number(max) : undefined;
      if (!partial && !validMarkupRange(minValue, maxValue)) throw badRequest('approved_markup_max must be greater than approved_markup_min, and both must be numbers');
      if (minProvided) out.approved_markup_min = minValue;
      if (maxProvided) out.approved_markup_max = maxValue;
    }

    if (currency !== undefined) {
      if (typeof currency !== 'string' || !/^[A-Za-z]{3}$/.test(currency)) throw badRequest('currency_code must be a 3-letter code');
      out.currency_code = currency.toUpperCase();
    }
    if (notes !== undefined) {
      if (notes !== null && (typeof notes !== 'string' || notes.length > 8000)) throw badRequest('functional_analysis_notes must be text up to 8000 characters');
      out.functional_analysis_notes = notes || null;
    }
    if (comparable !== undefined) {
      if (comparable !== null && (typeof comparable !== 'string' || comparable.length > 2000)) throw badRequest('comparable_data_reference must be text up to 2000 characters');
      out.comparable_data_reference = comparable || null;
    }
    if (body?.is_active !== undefined) {
      if (typeof body.is_active !== 'boolean') throw badRequest('is_active must be true or false');
      out.is_active = body.is_active;
    }
    return out;
  };

  // Every policy either starts or ends at this tenant - both sides of a pair can read it (see the
  // RLS policy), but only the FROM side may create or change it, same convention as
  // accounting.intercompany_relationships.
  app.get('/group/transfer-pricing/policies', async (req, res) => {
    try {
      const activeOnly = req.query.active !== 'false';
      let query = schema(req).from('transfer_pricing_policies').select('*')
        .or(`from_tenant.eq.${req.tenantId},to_tenant.eq.${req.tenantId}`)
        .order('created_at', { ascending: false });
      if (activeOnly) query = query.eq('is_active', true);
      const { data, error } = await query;
      if (error) throw error;
      res.json((data || []).map(toPolicy));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/group/transfer-pricing/policies', async (req, res) => {
    try {
      const values = validatePolicyBody(req.body);
      if (values.to_tenant === req.tenantId) throw badRequest('to_tenant must be a different company than the one creating the policy');
      const { data, error } = await schema(req).from('transfer_pricing_policies')
        .insert([{ from_tenant: req.tenantId, is_active: true, ...values }])
        .select();
      if (error) throw error;
      res.status(201).json(toPolicy(data[0]));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/group/transfer-pricing/policies/:id', async (req, res) => {
    try {
      const id = requireUuid(req.params.id, 'policy id');
      const values = validatePolicyBody(req.body, { partial: true });
      if (!Object.keys(values).length) throw badRequest('Nothing to update');
      const { data, error } = await schema(req).from('transfer_pricing_policies')
        .update({ ...values, updated_at: new Date().toISOString() })
        .eq('from_tenant', req.tenantId)
        .eq('id', id)
        .select();
      if (error) throw error;
      if (!data.length) throw notFound('Policy not found');
      res.json(toPolicy(data[0]));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/group/transfer-pricing/policies/:id', async (req, res) => {
    try {
      const id = requireUuid(req.params.id, 'policy id');
      const { data, error } = await schema(req).from('transfer_pricing_policies')
        .delete()
        .eq('from_tenant', req.tenantId)
        .eq('id', id)
        .select();
      if (error) throw error;
      if (!data.length) throw notFound('Policy not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // One intercompany invoice's own amount, plus the company on each side, straight from the
  // existing intercompany_invoices/invoices tables - nothing duplicated, just read for the check run.
  const loadInvoiceAmount = async (req, intercompanyInvoiceId) => {
    const { data, error } = await schema(req).from('intercompany_invoices')
      .select('id, from_tenant, to_tenant, invoice_id, invoices(amount)')
      .eq('id', intercompanyInvoiceId)
      .or(`from_tenant.eq.${req.tenantId},to_tenant.eq.${req.tenantId}`)
      .maybeSingle();
    if (error) throw error;
    if (!data) return null;
    return { fromTenant: data.from_tenant, toTenant: data.to_tenant, invoiceAmount: Number(data.invoices?.amount) };
  };

  // Run a batch of intercompany invoices against their pairs' policies. Nothing in the ledger stores
  // an intercompany transaction's cost basis, so the caller supplies it per invoice (from their own
  // costing/COGS records) - see transfer-pricing-calc.js's header comment for why. Every checked
  // invoice is written to transfer_pricing_checks (whether in range or flagged) so there is a record
  // of what was reviewed, not only of what failed.
  app.post('/group/transfer-pricing/checks/run', async (req, res) => {
    try {
      const items = Array.isArray(req.body?.items) ? req.body.items : [];
      if (!items.length) throw badRequest('items must be a non-empty list of { intercompany_invoice_id, cost_basis }');
      if (items.length > MAX_BATCH) throw badRequest(`At most ${MAX_BATCH} items per run`);

      const prepared = items.map((item) => ({
        intercompanyInvoiceId: requireUuid(item.intercompany_invoice_id, 'intercompany_invoice_id'),
        costBasis: requireAmount(item.cost_basis, 'cost_basis'),
      }));

      const invoiceLookups = await Promise.all(prepared.map((item) => loadInvoiceAmount(req, item.intercompanyInvoiceId)));
      const missing = prepared.filter((_, index) => !invoiceLookups[index]);
      if (missing.length) throw notFound(`Intercompany invoice not found or not visible to this company: ${missing[0].intercompanyInvoiceId}`);

      const entries = prepared.map((item, index) => ({
        intercompanyInvoiceId: item.intercompanyInvoiceId,
        costBasis: item.costBasis,
        fromTenant: invoiceLookups[index].fromTenant,
        toTenant: invoiceLookups[index].toTenant,
        invoiceAmount: invoiceLookups[index].invoiceAmount,
      }));

      const pairs = [...new Set(entries.map((entry) => `${entry.fromTenant}:${entry.toTenant}`))];
      const { data: policyRows, error: policyError } = await schema(req).from('transfer_pricing_policies')
        .select('*').eq('is_active', true)
        .or(pairs.map((pair) => { const [from, to] = pair.split(':'); return `and(from_tenant.eq.${from},to_tenant.eq.${to})`; }).join(','));
      if (policyError) throw policyError;

      const policies = (policyRows || []).map(toPolicy);
      const summary = runCheckBatch(entries, policies);

      let inserted = [];
      if (summary.results.length) {
        const rows = summary.results.map((row) => ({
          policy_id: row.policyId,
          intercompany_invoice_id: row.intercompanyInvoiceId,
          invoice_amount: row.invoiceAmount,
          cost_basis: row.costBasis,
          markup_pct: row.markupPct,
          in_range: row.inRange,
          flagged: row.flagged,
        }));
        const { data, error } = await schema(req).from('transfer_pricing_checks').insert(rows).select();
        if (error) throw error;
        inserted = data;
      }

      res.status(201).json({
        checked: summary.checked,
        flagged: summary.flagged,
        unpoliced: summary.unpoliced,
        unpolicedInvoices: summary.unpolicedEntries.map((entry) => entry.intercompanyInvoiceId),
        checks: inserted,
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/group/transfer-pricing/checks', async (req, res) => {
    try {
      const flaggedOnly = req.query.flagged === 'true';
      let query = schema(req).from('transfer_pricing_checks')
        .select('*, transfer_pricing_policies!inner(from_tenant, to_tenant)')
        .or(`from_tenant.eq.${req.tenantId},to_tenant.eq.${req.tenantId}`, { foreignTable: 'transfer_pricing_policies' })
        .order('checked_at', { ascending: false });
      if (flaggedOnly) query = query.eq('flagged', true);
      const { data, error } = await query;
      if (error) throw error;
      res.json((data || []).map((row) => ({
        id: row.id,
        policyId: row.policy_id,
        intercompanyInvoiceId: row.intercompany_invoice_id,
        invoiceAmount: Number(row.invoice_amount),
        costBasis: Number(row.cost_basis),
        markupPct: Number(row.markup_pct),
        inRange: row.in_range,
        flagged: row.flagged,
        checkedAt: row.checked_at,
      })));
    } catch (error) {
      sendError(res, error);
    }
  });
};
