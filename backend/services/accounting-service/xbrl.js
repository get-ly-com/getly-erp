// Minimal XBRL reporting (gap register: Financial Reporting, HIGH, public companies).
//
// Lets a tenant map its chart-of-accounts accounts onto a curated set of common IFRS/US-GAAP
// taxonomy concepts (accounting.xbrl_taxonomy_elements, seeded by migration 6352) and generate a
// minimal XBRL instance document from a period's balance sheet and profit-and-loss. The figures
// always come from the existing accounting.balance_sheet() / accounting.profit_and_loss() database
// functions - this module never recomputes a trial balance itself. The actual XML generation is the
// pure, unit-tested buildXbrlDocument() in ./xbrl-calc.js; this file is only wiring: read the
// mappings and taxonomy rows, flatten the two statements into line lists, call the generator.
//
// NOT a full XBRL/iXBRL compliance tool - see xbrl-calc.js's header for the caveats (curated concept
// set, no linkbase, no schema validation). Good for a company's own first pass, not a filing.
const {
  buildXbrlDocument,
  normalizeFramework,
} = require('./xbrl-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const CONCEPT_KEY_RE = /^[a-z][a-z0-9_]{0,59}$/;

module.exports = function registerXbrl(app, { sendError, UUID }) {
  const taxonomy = (req) => req.db.schema('accounting').from('xbrl_taxonomy_elements');
  const mappings = (req) => req.db.schema('accounting').from('xbrl_account_mappings');
  const accounts = (req) => req.db.schema('accounting').from('accounts');
  const ledger = (req) => req.db.schema('accounting');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  // Reference data: the curated taxonomy elements, optionally filtered to one framework.
  app.get('/xbrl/taxonomy', async (req, res) => {
    try {
      let query = taxonomy(req)
        .select('concept_key, taxonomy, qname, label, statement, period_type, balance')
        .order('concept_key');
      if (req.query.framework) query = query.eq('taxonomy', normalizeFramework(req.query.framework));
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // This tenant's account -> taxonomy-concept mappings, with the account's own code/name/type.
  app.get('/xbrl/mappings', async (req, res) => {
    try {
      const { data, error } = await mappings(req)
        .select('account_id, concept_key, updated_at, account:accounts(code, name, type)')
        .eq('tenant_id', req.tenantId)
        .order('account_id');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Map (or remap) one account to a taxonomy concept. One concept per account.
  app.put('/xbrl/mappings/:accountId', async (req, res) => {
    try {
      if (!UUID.test(req.params.accountId)) throw badRequest('Choose an account');
      const conceptKey = String(req.body?.concept_key || '').trim();
      if (!CONCEPT_KEY_RE.test(conceptKey)) throw badRequest('Choose a taxonomy concept');

      const { data: accountRows, error: accountError } = await accounts(req)
        .select('id')
        .eq('id', req.params.accountId)
        .eq('tenant_id', req.tenantId);
      if (accountError) throw accountError;
      if (!accountRows.length) return res.status(404).json({ error: 'Account not found' });

      const { data: knownConcept, error: conceptError } = await taxonomy(req)
        .select('concept_key')
        .eq('concept_key', conceptKey)
        .limit(1);
      if (conceptError) throw conceptError;
      if (!knownConcept.length) throw badRequest('That is not a known taxonomy concept');

      const { data, error } = await mappings(req)
        .upsert([{
          tenant_id: req.tenantId,
          account_id: req.params.accountId,
          concept_key: conceptKey,
          updated_by: req.userId,
          updated_at: new Date().toISOString(),
        }], { onConflict: 'tenant_id,account_id' })
        .select('account_id, concept_key, updated_at');
      if (error) throw error;
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Unmap an account.
  app.delete('/xbrl/mappings/:accountId', async (req, res) => {
    try {
      const { data, error } = await mappings(req)
        .delete()
        .eq('tenant_id', req.tenantId)
        .eq('account_id', req.params.accountId)
        .select('account_id');
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'No mapping for that account' });
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Generate a minimal XBRL instance document for a period: tags the balance sheet (as of
  // period_end) and the profit-and-loss (period_start..period_end) using this tenant's mappings.
  // ?format=json returns the structured result (tagged concepts, unmapped accounts) instead of XML.
  app.get('/xbrl/report', async (req, res) => {
    try {
      const framework = normalizeFramework(req.query.framework);
      const periodStart = req.query.period_start;
      const periodEnd = req.query.period_end;
      if (!DATE.test(periodStart || '')) throw badRequest('period_start must be YYYY-MM-DD');
      if (!DATE.test(periodEnd || '')) throw badRequest('period_end must be YYYY-MM-DD');

      const [bsResult, plResult, mappingRows, taxonomyRows] = await Promise.all([
        ledger(req).rpc('balance_sheet', { p_tenant: req.tenantId, p_as_of: periodEnd }),
        ledger(req).rpc('profit_and_loss', { p_tenant: req.tenantId, p_from: periodStart, p_to: periodEnd }),
        mappings(req).select('account_id, concept_key').eq('tenant_id', req.tenantId),
        taxonomy(req).select('concept_key, taxonomy, qname, period_type, statement').eq('taxonomy', framework),
      ]);
      if (bsResult.error) throw bsResult.error;
      if (plResult.error) throw plResult.error;
      if (mappingRows.error) throw mappingRows.error;
      if (taxonomyRows.error) throw taxonomyRows.error;

      const bs = bsResult.data || {};
      const pl = plResult.data || {};
      const balanceSheetLines = [...(bs.assets || []), ...(bs.liabilities || []), ...(bs.equity || [])];
      const profitAndLossLines = [...(pl.revenue || []), ...(pl.expenses || [])];

      const result = buildXbrlDocument({
        tenantId: req.tenantId,
        framework,
        currency: req.query.currency || 'USD',
        periodStart,
        periodEnd,
        balanceSheetLines,
        profitAndLossLines,
        mappings: mappingRows.data || [],
        taxonomyElements: taxonomyRows.data || [],
      });

      if (req.query.format === 'json') return res.json(result);

      res.set('Content-Type', 'application/xml');
      res.set('Content-Disposition', `attachment; filename="xbrl-${periodEnd}.xml"`);
      res.send(result.xml);
    } catch (error) {
      sendError(res, error);
    }
  });
};
