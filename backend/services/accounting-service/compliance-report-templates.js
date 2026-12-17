// Compliance report templates (Compliance Tracking gap register, MEDIUM priority: "Compliance
// reporting templates"): a tenant's own reusable layout for presenting compliance status (e.g.
// "Quarterly Board Compliance Report" -- which framework, which requirement/control groups, and
// a note on what evidence to include) so a new report does not start from scratch every time.
// Mirrors compliance.audit_engagement_templates' shape (migration 6391, audit-templates.js) --
// same tenant-owned-reusable-template pattern -- applied to a different report domain: this
// table backs compliance reports, not audit checklists.
// Table is compliance.report_templates, migration 6433.
const MAX_SECTIONS = 50;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

module.exports = function registerComplianceReportTemplates(app, { sendError, UUID }) {
  const templates = (req) => req.db.schema('compliance').from('report_templates');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (what) => Object.assign(new Error(`${what} not found`), { status: 404 });

  const requireId = (value, what) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${what} id`);
    return value;
  };

  const text = (value, max = 4000) => (value === undefined || value === null ? null : String(value).trim().slice(0, max) || null);

  const uuidList = (value, what) => {
    if (value === undefined || value === null) return [];
    if (!Array.isArray(value)) throw badRequest(`${what} must be a list of ids`);
    return value.map((id, index) => {
      if (!UUID_RE.test(String(id))) throw badRequest(`${what}[${index}] is not a valid id`);
      return String(id);
    });
  };

  // A section is { title, framework_id, requirement_ids, control_ids, note }: which framework
  // section and which requirement/control groups a report built from this template should
  // include, plus a free-text note on what evidence to attach. framework_id, requirement_ids and
  // control_ids are references into grc.frameworks / grc.requirements / grc.controls, recorded
  // by id only -- this table does not join to them, so a later rename or deletion there does not
  // break a saved template.
  const parseSections = (value) => {
    if (!Array.isArray(value) || value.length === 0) throw badRequest('sections must be a non-empty list');
    if (value.length > MAX_SECTIONS) throw badRequest(`A template can have at most ${MAX_SECTIONS} sections`);
    return value.map((section, index) => {
      if (!section || typeof section !== 'object') throw badRequest(`Section ${index + 1} must be an object`);
      const title = text(section.title, 300);
      if (!title) throw badRequest(`Section ${index + 1} needs a title`);
      const frameworkId = section.framework_id === undefined || section.framework_id === null ? null : section.framework_id;
      if (frameworkId !== null && !UUID_RE.test(String(frameworkId))) throw badRequest(`Section ${index + 1}: framework_id is not a valid id`);
      return {
        title,
        framework_id: frameworkId,
        requirement_ids: uuidList(section.requirement_ids, `Section ${index + 1}: requirement_ids`),
        control_ids: uuidList(section.control_ids, `Section ${index + 1}: control_ids`),
        note: text(section.note, 2000),
      };
    });
  };

  const templateFields = (body, { creating }) => {
    const row = {};
    if (creating || body.name !== undefined) {
      const name = text(body.name, 200);
      if (!name) throw badRequest('Template name is required');
      row.name = name;
    }
    if (body.description !== undefined) row.description = text(body.description);
    if (creating || body.sections !== undefined) row.sections = parseSections(body.sections);
    return row;
  };

  const loadTemplate = async (req) => {
    const id = requireId(req.params.id, 'template');
    const { data, error } = await templates(req).select('*')
      .eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Template');
    return data;
  };

  app.get('/compliance-report-templates', async (req, res) => {
    try {
      const { data, error } = await templates(req).select('*').eq('tenant_id', req.tenantId).order('name');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/compliance-report-templates', async (req, res) => {
    try {
      const row = templateFields(req.body || {}, { creating: true });
      const { data, error } = await templates(req)
        .insert([{ ...row, tenant_id: req.tenantId }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/compliance-report-templates/:id', async (req, res) => {
    try {
      res.json(await loadTemplate(req));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/compliance-report-templates/:id', async (req, res) => {
    try {
      const template = await loadTemplate(req);
      const row = templateFields(req.body || {}, { creating: false });
      if (Object.keys(row).length === 0) throw badRequest('Give at least one field to update');
      const { data, error } = await templates(req)
        .update({ ...row, updated_at: new Date().toISOString() })
        .eq('tenant_id', req.tenantId).eq('id', template.id)
        .select().maybeSingle();
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/compliance-report-templates/:id', async (req, res) => {
    try {
      const template = await loadTemplate(req);
      const { error } = await templates(req).delete().eq('tenant_id', req.tenantId).eq('id', template.id);
      if (error) throw error;
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });
};
