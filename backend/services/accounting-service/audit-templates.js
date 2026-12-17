// Audit engagement templates: a tenant's own reusable checklist for a recurring audit type, so a new
// engagement in audit-sampling.js does not have to start from a blank checklist or from one of the
// five built-in templates hard-coded in audit-sampling-calc.js (AUDIT_TEMPLATES). Those built-in
// templates are unchanged and still selected by template_key; a row here is selected by template_id
// when creating an engagement (see audit-sampling.js, POST /audit-engagements).
// Table is compliance.audit_engagement_templates, migration 6391.
const TEST_TYPES = ['attribute', 'monetary'];
const MAX_STEPS = 100;

module.exports = function registerAuditTemplates(app, { sendError, UUID }) {
  const templates = (req) => req.db.schema('compliance').from('audit_engagement_templates');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (what) => Object.assign(new Error(`${what} not found`), { status: 404 });

  const requireId = (value, what) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${what} id`);
    return value;
  };

  const text = (value, max = 4000) => (value === undefined || value === null ? null : String(value).trim().slice(0, max) || null);

  // A step is { title, area, test_type }: the same shape as a built-in AUDIT_TEMPLATES step, minus
  // sox_control_id (a control belongs to one engagement's checklist, not to a reusable template).
  const parseSteps = (value) => {
    if (!Array.isArray(value) || value.length === 0) throw badRequest('steps must be a non-empty list');
    if (value.length > MAX_STEPS) throw badRequest(`A template can have at most ${MAX_STEPS} steps`);
    return value.map((step, index) => {
      if (!step || typeof step !== 'object') throw badRequest(`Step ${index + 1} must be an object`);
      const title = text(step.title, 300);
      if (!title) throw badRequest(`Step ${index + 1} needs a title`);
      const testType = step.test_type === undefined || step.test_type === null ? null : step.test_type;
      if (testType !== null && !TEST_TYPES.includes(testType)) throw badRequest(`Step ${index + 1}: test_type must be attribute or monetary`);
      return { title, area: text(step.area, 100), test_type: testType };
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
    if (creating || body.steps !== undefined) row.steps = parseSteps(body.steps);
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

  app.get('/audit-engagement-templates', async (req, res) => {
    try {
      const { data, error } = await templates(req).select('*').eq('tenant_id', req.tenantId).order('name');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/audit-engagement-templates', async (req, res) => {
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

  app.get('/audit-engagement-templates/:id', async (req, res) => {
    try {
      res.json(await loadTemplate(req));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/audit-engagement-templates/:id', async (req, res) => {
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

  app.delete('/audit-engagement-templates/:id', async (req, res) => {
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
