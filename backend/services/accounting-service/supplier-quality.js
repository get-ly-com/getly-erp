// Supplier quality management (Quality Management gap register, MEDIUM priority, migration 6390).
// Thin route layer over accounting.supplier_capas / accounting.supplier_quality_audits (plain
// tables, RLS-protected -- see the migration for why no new calc lives in the database) plus the
// read-only accounting.supplier_quality_summary() function, which reuses the existing
// inventory.supplier_returns signal instead of duplicating it. RLS roles: owner, admin, accountant,
// viewer (viewer reads only); every write below goes through RLS on the live request's own client,
// so this layer only adds friendlier 400s and consistent route shapes.
const {
  SupplierQualityError,
  requireId,
  validateCapaInput,
  validateCapaUpdate,
  validateAuditInput,
  CAPA_STATUSES
} = require('./supplier-quality-calc');

const CAPA_COLUMNS = 'id, vendor_id, title, source, severity, status, description, root_cause, '
  + 'corrective_action, preventive_action, due_on, owner_id, created_by, created_at, updated_at, closed_at';
const AUDIT_COLUMNS = 'id, vendor_id, audited_on, auditor_name, certification, certificate_expires_on, '
  + 'score, result, notes, created_by, created_at';

module.exports = function supplierQuality(app, { sendError }) {
  const capas = (req) => req.db.schema('accounting').from('supplier_capas');
  const audits = (req) => req.db.schema('accounting').from('supplier_quality_audits');

  // List CAPAs, optionally filtered to one supplier and/or one status.
  app.get('/supplier-quality/capas', async (req, res) => {
    try {
      const { vendor_id: vendorId, status } = req.query;
      if (status !== undefined && !CAPA_STATUSES.includes(status)) throw new SupplierQualityError('Unknown status');
      let query = capas(req).select(CAPA_COLUMNS).eq('tenant_id', req.tenantId).order('created_at', { ascending: false });
      if (vendorId !== undefined) query = query.eq('vendor_id', requireId(vendorId, 'a supplier'));
      if (status !== undefined) query = query.eq('status', status);
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/supplier-quality/capas/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a corrective action');
      const { data, error } = await capas(req).select(CAPA_COLUMNS).eq('id', id).eq('tenant_id', req.tenantId).maybeSingle();
      if (error) throw error;
      if (!data) return res.status(404).json({ error: 'Corrective action not found' });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Raise a corrective action request against a supplier.
  app.post('/supplier-quality/capas', async (req, res) => {
    try {
      const row = validateCapaInput(req.body || {});
      const { data, error } = await capas(req).insert([{ ...row, tenant_id: req.tenantId }]).select(CAPA_COLUMNS).single();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Update a CAPA's narrative/severity/status (not its supplier or source).
  app.put('/supplier-quality/capas/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a corrective action');
      const row = validateCapaUpdate(req.body || {});
      const { data, error } = await capas(req).update(row).eq('id', id).eq('tenant_id', req.tenantId).select(CAPA_COLUMNS).maybeSingle();
      if (error) throw error;
      if (!data) return res.status(404).json({ error: 'Corrective action not found' });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/supplier-quality/capas/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a corrective action');
      const { data, error } = await capas(req).delete().eq('id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data?.length) return res.status(404).json({ error: 'Corrective action not found' });
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // List audits/certifications on file, optionally for one supplier.
  app.get('/supplier-quality/audits', async (req, res) => {
    try {
      const { vendor_id: vendorId } = req.query;
      let query = audits(req).select(AUDIT_COLUMNS).eq('tenant_id', req.tenantId).order('audited_on', { ascending: false });
      if (vendorId !== undefined) query = query.eq('vendor_id', requireId(vendorId, 'a supplier'));
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Record a completed supplier quality audit or certification.
  app.post('/supplier-quality/audits', async (req, res) => {
    try {
      const row = validateAuditInput(req.body || {});
      const { data, error } = await audits(req).insert([{ ...row, tenant_id: req.tenantId }]).select(AUDIT_COLUMNS).single();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/supplier-quality/audits/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'an audit');
      const { data, error } = await audits(req).delete().eq('id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data?.length) return res.status(404).json({ error: 'Audit not found' });
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // One supplier's quality summary: open/closed/critical-open CAPA counts, the most recent audit,
  // and the existing inventory.supplier_returns signal for the last 12 months (reused, not copied).
  app.get('/supplier-quality/vendors/:id/summary', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a supplier');
      const { data, error } = await req.db.schema('accounting')
        .rpc('supplier_quality_summary', { p_tenant: req.tenantId, p_vendor_id: id })
        .maybeSingle();
      if (error) throw error;
      res.json(data || {
        vendor_id: id,
        open_capas: 0,
        closed_capas: 0,
        critical_open_capas: 0,
        last_audit_on: null,
        last_audit_result: null,
        last_audit_score: null,
        returns_last_12m: 0,
        returns_value_last_12m: 0
      });
    } catch (error) {
      sendError(res, error);
    }
  });
};
