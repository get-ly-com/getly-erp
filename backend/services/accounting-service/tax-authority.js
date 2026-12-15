// Tax authority integration framework (ERP gap register: "Tax authority API integrations").
//
// A live connection to a government VAT/GST or corporate-tax filing system needs real, per-
// jurisdiction credentials this project does not have and should not fabricate - same stance as
// the payment-gateway integrations elsewhere in accounting-service: bring-your-own, test-mode only.
// What these routes give the product instead is the real, usable surface a connector plugs into:
//   - manage a per-jurisdiction connector registry (accounting.tax_authority_connectors)
//   - queue and track tax authority submissions (accounting.tax_submissions): what would be sent,
//     when, and the result, with retry
// Nothing below calls a government API. POST /tax-authority/submissions/:id/result is where a real
// connector would report back what the authority said; until one exists, a person can record a
// result by hand (e.g. after filing manually) so the history stays accurate, or it stays pending.
//
// Pure validation (jurisdiction codes, enums, period ranges, retry eligibility) lives in
// ./tax-authority-calc.js. RLS (owner/admin/accountant write, viewer read, owner/admin delete) from
// migration 6357 does the access control; req.db is the signed-in user's own client.
const {
  normalizeConnectorInput,
  normalizeSyncStatus,
  normalizeSubmissionInput,
  normalizeResultInput,
  canRetry,
  nextRetryCount,
} = require('./tax-authority-calc');

module.exports = function registerTaxAuthority(app, { sendError, UUID }) {
  const connectors = (req) => req.db.schema('accounting').from('tax_authority_connectors');
  const submissions = (req) => req.db.schema('accounting').from('tax_submissions');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const requireId = (value, label) => {
    if (!UUID.test(value || '')) throw badRequest(`Choose ${label}`);
    return value;
  };

  // ---------- connector registry ----------

  app.get('/tax-authority/connectors', async (req, res) => {
    try {
      const { jurisdiction, tax_type, enabled } = req.query;
      let query = connectors(req).select('*').eq('tenant_id', req.tenantId).order('jurisdiction').order('name');
      if (jurisdiction !== undefined) query = query.eq('jurisdiction', String(jurisdiction).toUpperCase());
      if (tax_type !== undefined) query = query.eq('tax_type', tax_type);
      if (enabled !== undefined) query = query.eq('enabled', enabled === 'true');
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/tax-authority/connectors/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a connector');
      const { data, error } = await connectors(req).select('*').eq('id', id).eq('tenant_id', req.tenantId).maybeSingle();
      if (error) throw error;
      if (!data) return res.status(404).json({ error: 'Connector not found' });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/tax-authority/connectors', async (req, res) => {
    try {
      const fields = normalizeConnectorInput(req.body || {});
      const { data, error } = await connectors(req)
        .insert([{ tenant_id: req.tenantId, ...fields }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/tax-authority/connectors/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a connector');
      const fields = normalizeConnectorInput(req.body || {});
      const { data, error } = await connectors(req)
        .update(fields)
        .eq('id', id)
        .eq('tenant_id', req.tenantId)
        .select();
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Connector not found' });
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Record the outcome of a sync attempt (success/failed) a real connector would report, or that a
  // person records after running one manually.
  app.post('/tax-authority/connectors/:id/sync-status', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a connector');
      const lastSyncStatus = normalizeSyncStatus(req.body?.last_sync_status);
      const { data, error } = await connectors(req)
        .update({ last_sync_status: lastSyncStatus, last_sync_at: new Date().toISOString() })
        .eq('id', id)
        .eq('tenant_id', req.tenantId)
        .select();
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Connector not found' });
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/tax-authority/connectors/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a connector');
      const { data, error } = await connectors(req).delete().eq('id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Connector not found' });
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- submission queue / log ----------

  app.get('/tax-authority/submissions', async (req, res) => {
    try {
      const { connector_id, status } = req.query;
      let query = submissions(req)
        .select('*, connector:tax_authority_connectors(id, name, jurisdiction, tax_type)')
        .eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: false });
      if (connector_id !== undefined) query = query.eq('connector_id', requireId(connector_id, 'a connector'));
      if (status !== undefined) query = query.eq('status', status);
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/tax-authority/submissions/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a submission');
      const { data, error } = await submissions(req)
        .select('*, connector:tax_authority_connectors(id, name, jurisdiction, tax_type)')
        .eq('id', id)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (error) throw error;
      if (!data) return res.status(404).json({ error: 'Submission not found' });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Queue a submission for a connector. This only records intent (status: pending); it does not
  // call anything. A real connector (or a person filing manually) later marks it submitted/resulted.
  app.post('/tax-authority/connectors/:connectorId/submissions', async (req, res) => {
    try {
      const connectorId = requireId(req.params.connectorId, 'a connector');
      const { data: connectorRows, error: connectorError } = await connectors(req)
        .select('id')
        .eq('id', connectorId)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (connectorError) throw connectorError;
      if (!connectorRows) return res.status(404).json({ error: 'Connector not found' });

      const fields = normalizeSubmissionInput(req.body || {});
      const { data, error } = await submissions(req)
        .insert([{ tenant_id: req.tenantId, connector_id: connectorId, ...fields }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Mark a queued submission as having actually been sent (status: submitted). Still not a live
  // call - this is the record a real connector writes immediately before/after it calls the
  // authority's API, or that a person records after filing by hand.
  app.post('/tax-authority/submissions/:id/submit', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a submission');
      const { data, error } = await submissions(req)
        .update({ status: 'submitted', submitted_at: new Date().toISOString() })
        .eq('id', id)
        .eq('tenant_id', req.tenantId)
        .eq('status', 'pending')
        .select();
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Submission not found or not pending' });
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Record the authority's result for a submission (accepted/rejected/failed), with its reference.
  app.post('/tax-authority/submissions/:id/result', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a submission');
      const fields = normalizeResultInput(req.body || {});
      const { data, error } = await submissions(req)
        .update(fields)
        .eq('id', id)
        .eq('tenant_id', req.tenantId)
        .select();
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Submission not found' });
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Put a submission back in the queue (pending) after a failed attempt, bumping retry_count.
  app.post('/tax-authority/submissions/:id/retry', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a submission');
      const { data: rows, error: findError } = await submissions(req)
        .select('id, status, retry_count')
        .eq('id', id)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (findError) throw findError;
      if (!rows) return res.status(404).json({ error: 'Submission not found' });
      if (!canRetry(rows)) return res.status(409).json({ error: 'Only a pending or failed submission can be retried' });

      const { data, error } = await submissions(req)
        .update({
          status: 'pending',
          retry_count: nextRetryCount(rows.retry_count),
          submitted_at: null,
          response_reference: null,
          response_message: null,
        })
        .eq('id', id)
        .eq('tenant_id', req.tenantId)
        .select();
      if (error) throw error;
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });
};
