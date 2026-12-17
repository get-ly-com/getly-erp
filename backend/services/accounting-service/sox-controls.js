// SOX key-control library and control testing routes. Rules live in ./sox-control-calc.js;
// this file validates input, maps rows to the calc shapes and stores the results.
const {
  KEY_CONTROLS,
  assertPeriod,
  conflictFromDatabaseError,
  validateControl,
  testControl,
  rankOverdue,
} = require('./sox-control-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const todayIso = () => new Date().toISOString().slice(0, 10);

module.exports = function registerSoxControls(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('compliance');
  const controls = (req) => schema(req).from('sox_controls');
  const samples = (req) => schema(req).from('sox_control_samples');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = () => Object.assign(new Error('Control not found'), { status: 404 });

  // compliance.*'s own gate functions raise plain messages (see migration 6393): a role refusal and a
  // missing row both come back as Postgres error P0001. Treat "not found" as 404 and anything else
  // (role refusals) as 400, mirroring procurement-contracts.js's fromRpcError.
  const fromRpcError = (error) => {
    if (error?.code === 'P0001') {
      const status = /not found$/i.test(error.message || '') ? 404 : 400;
      return Object.assign(new Error(error.message), { status });
    }
    return error;
  };

  const callRpc = async (req, name, params = {}) => {
    const { data, error } = await schema(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw fromRpcError(error);
    return data;
  };

  const requireId = (value) => {
    if (!UUID.test(value || '')) throw badRequest('Invalid control id');
    return value;
  };

  const toControlRow = (body) => ({
    code: String(body.code || '').trim(),
    name: String(body.name || '').trim(),
    process: body.process || null,
    objective: body.objective || null,
    control_type: body.control_type || 'detective',
    frequency: body.frequency,
    owner_role: body.owner_role || null,
    owner_name: body.owner_name || null,
    evidence_requirement: body.evidence_requirement || null,
    requires_approval: body.requires_approval !== false,
  });

  const toCalcControl = (row) => ({
    code: row.code,
    name: row.name,
    frequency: row.frequency,
    controlType: row.control_type,
    ownerRole: row.owner_role,
    ownerName: row.owner_name,
    evidenceRequirement: row.evidence_requirement,
    requiresApproval: row.requires_approval,
  });

  const toCalcSample = (row) => ({
    sampleId: row.sample_ref,
    evidenceRef: row.evidence_ref,
    evidenceDate: row.evidence_date,
    preparer: row.preparer,
    approver: row.approver,
  });

  const loadControl = async (req) => {
    const id = requireId(req.params.id);
    const { data, error } = await controls(req).select('*')
      .eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound();
    return data;
  };

  app.get('/sox-controls', async (req, res) => {
    try {
      const { data, error } = await controls(req).select('*')
        .eq('tenant_id', req.tenantId)
        .order('code');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/sox-controls', async (req, res) => {
    try {
      const row = toControlRow(req.body || {});
      const errors = validateControl(toCalcControl(row));
      if (errors.length) throw badRequest(errors.join('; '));
      const { data, error } = await controls(req)
        .insert([{ ...row, tenant_id: req.tenantId }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Adds the built-in key control library for this company. Existing codes are left untouched.
  app.post('/sox-controls/library', async (req, res) => {
    try {
      const rows = KEY_CONTROLS.map((control) => ({
        tenant_id: req.tenantId,
        code: control.code,
        name: control.name,
        process: control.process,
        objective: control.objective,
        control_type: control.controlType,
        frequency: control.frequency,
        owner_role: control.ownerRole,
        evidence_requirement: control.evidenceRequirement,
        requires_approval: control.requiresApproval,
      }));
      const { data, error } = await controls(req)
        .upsert(rows, { onConflict: 'tenant_id,code', ignoreDuplicates: true })
        .select();
      if (error) throw error;
      res.status(201).json({ added: (data || []).length });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/sox-controls/:id/samples', async (req, res) => {
    try {
      const id = requireId(req.params.id);
      const { data, error } = await samples(req).select('*')
        .eq('tenant_id', req.tenantId).eq('control_id', id)
        .order('evidence_date');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/sox-controls/:id/samples', async (req, res) => {
    try {
      const control = await loadControl(req);
      const body = req.body || {};
      const sampleRef = String(body.sample_id || '').trim();
      if (!sampleRef) throw badRequest('Sample id is required');
      if (body.evidence_date && !DATE.test(body.evidence_date)) throw badRequest('evidence_date must be YYYY-MM-DD');
      const { data, error } = await samples(req)
        .insert([{
          tenant_id: req.tenantId,
          control_id: control.id,
          sample_ref: sampleRef,
          evidence_ref: body.evidence_ref || null,
          evidence_date: body.evidence_date || null,
          preparer: body.preparer || null,
          approver: body.approver || null,
        }])
        .select();
      if (error) throw conflictFromDatabaseError(error) || error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/sox-controls/:id/runs', async (req, res) => {
    try {
      const id = requireId(req.params.id);
      const { data, error } = await schema(req).from('sox_test_runs').select('*')
        .eq('tenant_id', req.tenantId).eq('control_id', id)
        .order('tested_at', { ascending: false });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Tests the control over a period: every sample attached to it is checked, and the run is stored.
  app.post('/sox-controls/:id/test', async (req, res) => {
    try {
      const control = await loadControl(req);
      const period = { start: req.body?.period_start, end: req.body?.period_end };
      if (!DATE.test(period.start || '') || !DATE.test(period.end || '')) {
        throw badRequest('period_start and period_end must be YYYY-MM-DD');
      }
      try {
        assertPeriod(period);
      } catch (error) {
        throw badRequest(error.message);
      }

      const { data: sampleRows, error: sampleError } = await samples(req).select('*')
        .eq('tenant_id', req.tenantId).eq('control_id', control.id);
      if (sampleError) throw sampleError;

      const result = testControl({
        control: toCalcControl(control),
        samples: (sampleRows || []).map(toCalcSample),
        period,
      });

      const { data, error } = await schema(req).from('sox_test_runs')
        .insert([{
          tenant_id: req.tenantId,
          control_id: control.id,
          period_start: period.start,
          period_end: period.end,
          result: result.result,
          sample_size: result.sampleSize,
          exception_count: result.exceptionCount,
          exceptions: result.exceptions,
          control_reasons: result.controlReasons,
        }])
        .select();
      if (error) throw error;
      res.status(201).json({ ...result, runId: data[0].id });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Control testing automation, read side: which active, calendar-cadence controls are due for a
  // fresh test right now (compliance.sox_control_overdue computes next_due from the latest passed-in
  // sox_test_runs period, or the control's own created_at when it has never been tested). Ranked
  // most-overdue-first in JS (rankOverdue) so a dashboard or the nightly notification can lead with
  // the control that has gone longest without a test. per_event controls are event-driven, not
  // calendar-driven, and are never listed here.
  app.get('/sox-controls/overdue', async (req, res) => {
    try {
      const rows = await callRpc(req, 'sox_control_overdue');
      res.json(rankOverdue(rows || [], todayIso()));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Runs the overdue-control notification sweep for this tenant right now, instead of waiting for the
  // nightly cron job (compliance.sox_control_alerts(), migration 6393). Gated to owner/admin/accountant
  // inside compliance.sox_control_alerts_run() -- this route does not duplicate that check.
  app.post('/sox-controls/overdue/alerts/run', async (req, res) => {
    try {
      const summary = await callRpc(req, 'sox_control_alerts_run');
      res.json(summary);
    } catch (error) {
      sendError(res, error);
    }
  });
};
