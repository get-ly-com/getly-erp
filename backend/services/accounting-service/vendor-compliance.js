// Vendor compliance automation routes.
// grc.vendor_compliance_requirements (what documents a tenant requires, and from which vendor
// tier up) is a plain settings table, like accounting.dunning_steps -- CRUD straight through
// PostgREST. grc.vendor_compliance_status and grc.vendor_compliance_flags (migration
// 6371_vendor_compliance_requirements.sql) already do the per-vendor and fleet-wide expiry
// flagging in SQL; this file calls them by RPC and reshapes the result via
// ./vendor-compliance-calc.js, same pattern as einvoice-compliance.js.
const { parseRequirementInput, summarizeChecklist, summarizeFlags } = require('./vendor-compliance-calc');

module.exports = function registerVendorCompliance(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('grc');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const requireUuid = (value, label) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${label}`);
    return value;
  };

  // ---------- requirements (settings) ----------

  app.get('/governance/vendor-compliance/requirements', async (req, res) => {
    try {
      const { data, error } = await schema(req).from('vendor_compliance_requirements')
        .select('*').eq('tenant_id', req.tenantId).order('title');
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/governance/vendor-compliance/requirements', async (req, res) => {
    try {
      const values = parseRequirementInput(req.body);
      const { data, error } = await schema(req).from('vendor_compliance_requirements')
        .insert([{ tenant_id: req.tenantId, ...values }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/governance/vendor-compliance/requirements/:id', async (req, res) => {
    try {
      const id = requireUuid(req.params.id, 'requirement id');
      const values = parseRequirementInput({ ...req.body, kind: req.body?.kind });
      const { data, error } = await schema(req).from('vendor_compliance_requirements')
        .update({ ...values, updated_at: new Date().toISOString() })
        .eq('tenant_id', req.tenantId)
        .eq('id', id)
        .select();
      if (error) throw error;
      if (!data.length) throw notFound('Requirement not found');
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/governance/vendor-compliance/requirements/:id', async (req, res) => {
    try {
      const id = requireUuid(req.params.id, 'requirement id');
      const { data, error } = await schema(req).from('vendor_compliance_requirements')
        .delete()
        .eq('tenant_id', req.tenantId)
        .eq('id', id)
        .select();
      if (error) throw error;
      if (!data.length) throw notFound('Requirement not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- per-vendor checklist ----------

  app.get('/governance/vendor-compliance/vendors/:profileId/checklist', async (req, res) => {
    try {
      const profileId = requireUuid(req.params.profileId, 'vendor profile id');
      const { data, error } = await schema(req).rpc('vendor_compliance_status', {
        p_tenant: req.tenantId,
        p_profile: profileId,
      });
      if (error) throw error;
      res.json(summarizeChecklist(data));
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- fleet-wide flagging dashboard ----------

  app.get('/governance/vendor-compliance/flags', async (req, res) => {
    try {
      const { data, error } = await schema(req).rpc('vendor_compliance_flags', {
        p_tenant: req.tenantId,
      });
      if (error) throw error;
      res.json(summarizeFlags(data));
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- upload a compliance document ----------

  app.post('/governance/vendor-compliance/vendors/:profileId/documents', async (req, res) => {
    try {
      const profileId = requireUuid(req.params.profileId, 'vendor profile id');
      const { data, error } = await schema(req).rpc('save_vendor_compliance_doc', {
        p_tenant: req.tenantId,
        p_id: null,
        p_data: { ...req.body, profile_id: profileId },
      });
      if (error) throw error;
      res.status(201).json({ id: data });
    } catch (error) {
      sendError(res, error);
    }
  });
};
