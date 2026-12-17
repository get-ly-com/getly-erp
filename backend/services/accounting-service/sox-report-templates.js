// SOX reporting templates: a tenant's own reusable structure for the recurring SOX reporting package
// (e.g. "Q3 Management Certification"), so a new reporting period does not start from a blank page.
// CRUD here mirrors ./audit-templates.js exactly (compliance.audit_engagement_templates, migration
// 6391) applied to a different report domain: a SOX report/certification package, not an audit
// engagement checklist. Table is compliance.sox_report_templates, migration 6432.
//
// Report generation (GET /sox-report-templates/:id/report) is read-only and deterministic: it loads
// compliance.sox_controls and compliance.sox_test_runs for the tenant and assembles the report with
// ./sox-report-calc.js. No AI, no narrative text — structured data only, for a human to write the
// certification narrative from. Distinct from ./sox-dashboard.js, which is a rolling analytics rollup,
// not a report built from a saved template for one fixed period.
const { REPORT_TYPES, validateSections, buildReport } = require('./sox-report-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;

module.exports = function registerSoxReportTemplates(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('compliance');
  const templates = (req) => schema(req).from('sox_report_templates');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (what) => Object.assign(new Error(`${what} not found`), { status: 404 });

  const requireId = (value, what) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${what} id`);
    return value;
  };

  const text = (value, max = 4000) => (value === undefined || value === null ? null : String(value).trim().slice(0, max) || null);

  const parseSections = (value) => {
    try {
      return validateSections(value);
    } catch (error) {
      throw badRequest(error.message);
    }
  };

  const templateFields = (body, { creating }) => {
    const row = {};
    if (creating || body.name !== undefined) {
      const name = text(body.name, 200);
      if (!name) throw badRequest('Template name is required');
      row.name = name;
    }
    if (body.description !== undefined) row.description = text(body.description);
    if (creating || body.report_type !== undefined) {
      const reportType = body.report_type;
      if (!REPORT_TYPES.includes(reportType)) throw badRequest(`report_type must be one of: ${REPORT_TYPES.join(', ')}`);
      row.report_type = reportType;
    }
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

  app.get('/sox-report-templates', async (req, res) => {
    try {
      const { data, error } = await templates(req).select('*').eq('tenant_id', req.tenantId).order('name');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/sox-report-templates', async (req, res) => {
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

  app.get('/sox-report-templates/:id', async (req, res) => {
    try {
      res.json(await loadTemplate(req));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/sox-report-templates/:id', async (req, res) => {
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

  app.delete('/sox-report-templates/:id', async (req, res) => {
    try {
      const template = await loadTemplate(req);
      const { error } = await templates(req).delete().eq('tenant_id', req.tenantId).eq('id', template.id);
      if (error) throw error;
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // Assembles the actual report for a saved template over [period_start, period_end]: read-only,
  // deterministic, drawn from the tenant's own live compliance.sox_controls and sox_test_runs rows.
  app.get('/sox-report-templates/:id/report', async (req, res) => {
    try {
      const template = await loadTemplate(req);
      const { period_start: start, period_end: end } = req.query || {};
      if (!DATE.test(start || '') || !DATE.test(end || '')) {
        throw badRequest('period_start and period_end must be YYYY-MM-DD');
      }
      if (end < start) throw badRequest('period_end must be on or after period_start');

      const [controlsResult, runsResult] = await Promise.all([
        schema(req).from('sox_controls')
          .select('id, code, name, process, control_type, owner_role, owner_name, status')
          .eq('tenant_id', req.tenantId),
        schema(req).from('sox_test_runs')
          .select('id, control_id, result, tested_at, exception_count, exceptions')
          .eq('tenant_id', req.tenantId),
      ]);
      if (controlsResult.error) throw controlsResult.error;
      if (runsResult.error) throw runsResult.error;

      const report = buildReport({
        template,
        controls: controlsResult.data || [],
        runs: runsResult.data || [],
        period: { start, end },
      });
      res.json(report);
    } catch (error) {
      sendError(res, error);
    }
  });
};
