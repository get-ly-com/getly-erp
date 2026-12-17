// Regulatory requirements library routes.
//
// The catalogue (grc.framework_library / grc.framework_library_items -- GDPR, SOC 2, ISO 27001,
// HIPAA, PCI DSS v4, Saudi PDPL+GDPR, each with clause-level items) and the tenant-side adoption,
// requirement-to-control mapping, readiness scoring and audit-pack export (grc.adopt_framework,
// grc.framework_items, grc.control_items, grc.compliance_controls, grc.xf_overview,
// grc.xf_audit_pack) already exist in the database; this file is the first route layer in front of
// them. Role enforcement (owner/admin/accountant/viewer) happens where it already lived: RLS on the
// tables for reads, and accounting.require_manager / accounting.require_member inside the
// SECURITY DEFINER functions for writes -- same pattern as vendor-compliance.js.
const { parseAdoptInput, parseItemInput, shapeOverview, requireId } = require('./regulatory-library-calc');

module.exports = function registerRegulatoryLibrary(app, { sendError }) {
  const schema = (req) => req.db.schema('grc');

  // ---------- catalogue + adopted frameworks + readiness (one call) ----------

  app.get('/governance/regulatory-library/overview', async (req, res) => {
    try {
      const { data, error } = await schema(req).rpc('xf_overview', { p_tenant: req.tenantId });
      if (error) throw error;
      res.json(shapeOverview(data));
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- adopt a framework from the catalogue ----------

  app.post('/governance/regulatory-library/adopt', async (req, res) => {
    try {
      const { key } = parseAdoptInput(req.body);
      const { data, error } = await schema(req).rpc('adopt_framework', { p_tenant: req.tenantId, p_key: key });
      if (error) throw error;
      res.status(201).json({ id: data });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- update one requirement: applicability, note, mapped controls ----------

  app.put('/governance/regulatory-library/items/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'requirement id');
      const values = parseItemInput(req.body);
      const { error } = await schema(req).rpc('save_item', { p_tenant: req.tenantId, p_id: id, p_data: values });
      if (error) throw error;
      res.status(200).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- export one adopted framework as an audit-ready evidence pack ----------

  app.get('/governance/regulatory-library/frameworks/:id/audit-pack', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'framework id');
      const { data, error } = await schema(req).rpc('xf_audit_pack', { p_tenant: req.tenantId, p_framework: id });
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });
};
