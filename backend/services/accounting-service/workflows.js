// Workflow-automation routes: a thin layer over the pre-existing core.workflow_* RPCs (found live
// via Supabase MCP, wired here for the first time -- see the wave-13 closing-audit note on the
// orphaned core.workflows subsystem). This wave covers definition CRUD, version history and a
// side-effect-free test-run preview ONLY. It deliberately does not wire:
//   - core.workflow_nl_* (natural-language authoring; a separate, bigger feature)
//   - any path that calls core.wf_on_event() or otherwise fires a workflow for real -- that
//     function sends real notifications and real signed webhook calls to external URLs, which is
//     out of scope for this wave (see the task's "trigger/execution engine" carve-out).
//
// core.workflow_test_run() IS wired, as /workflows/:id/test-run, because it is a true dry run: it
// returns 'nothing_sent: true' and its only write is stamping tested_at/tested_by/tested_events on
// the current workflow_versions row. It sends no notification and calls no webhook.
//
// Every RPC here is SECURITY DEFINER and calls core.wf_require_manager(p_tenant) itself, which
// raises P0001 for anyone who isn't tenant owner/admin -- these routes do not duplicate that
// check, matching sox-controls.js / access-certification.js's existing precedent in this service.
//
// GET    /workflows                               -- owner, admin only (enforced in the RPC)
// GET    /workflows/:id/versions                  -- owner, admin only
// POST   /workflows                                -- owner, admin only
// PUT    /workflows/:id                            -- owner, admin only
// DELETE /workflows/:id                             -- owner, admin only
// POST   /workflows/:id/versions/:version/restore   -- owner, admin only
// POST   /workflows/:id/test-run                    -- owner, admin only; no side effects on real data
const {
  validateWorkflowInput,
  parseVersion,
  parseTestRunLimit,
  parseTestRunEvent
} = require('./workflows-calc');

module.exports = function registerWorkflows(app, { sendError, UUID }) {
  const core = (req) => req.db.schema('core');

  // core.wf_require_manager raises P0001 for a role refusal; a missing row also comes back as
  // P0001 ("Workflow not found" / "That version was not found" / ...). Mirror
  // access-certification.js's fromRpcError: treat the "not found" wording as 404, anything else
  // (role refusals, validation messages) as 400.
  const fromRpcError = (error) => {
    if (error?.code === 'P0001') {
      const status = /not found$/i.test(error.message || '') ? 404 : 400;
      return Object.assign(new Error(error.message), { status });
    }
    return error;
  };

  const callRpc = async (req, name, params = {}) => {
    const { data, error } = await core(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw fromRpcError(error);
    return data;
  };

  const requireWorkflowId = (value) => {
    if (!UUID.test(value || '')) throw Object.assign(new Error('Workflow not found'), { status: 404 });
    return value;
  };

  // The full read model this service exposes today: workflow definitions, recent runs, the event
  // fields available to build conditions/templates from, and who can be notified. Exactly what
  // core.workflows_overview() already assembles for a dashboard -- see migration history; this
  // route does not reshape it.
  app.get('/workflows', async (req, res) => {
    try {
      const data = await callRpc(req, 'workflows_overview');
      res.json(data || { workflows: [], runs: [], events: {}, people: [] });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/workflows/:id/versions', async (req, res) => {
    try {
      const data = await callRpc(req, 'workflow_versions', { p_id: requireWorkflowId(req.params.id) });
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/workflows', async (req, res) => {
    try {
      const input = validateWorkflowInput(req.body);
      const data = await callRpc(req, 'workflow_save', { p_id: null, p_data: input });
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/workflows/:id', async (req, res) => {
    try {
      const id = requireWorkflowId(req.params.id);
      const input = validateWorkflowInput(req.body);
      const data = await callRpc(req, 'workflow_save', { p_id: id, p_data: input });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/workflows/:id', async (req, res) => {
    try {
      await callRpc(req, 'workflow_delete', { p_id: requireWorkflowId(req.params.id) });
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Rolls the workflow's live definition back to an earlier saved version. The RPC itself refuses
  // a no-op restore (version already matches) and records the rollback as a new version entry.
  app.post('/workflows/:id/versions/:version/restore', async (req, res) => {
    try {
      const id = requireWorkflowId(req.params.id);
      const version = parseVersion(req.params.version);
      const data = await callRpc(req, 'workflow_version_restore', { p_id: id, p_version: version });
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Dry run only: shows which of the workflow's recent matching events would have fired it, and
  // what each action would have done, without sending anything. See core.workflow_test_run()'s
  // own 'nothing_sent: true' contract.
  app.post('/workflows/:id/test-run', async (req, res) => {
    try {
      const id = requireWorkflowId(req.params.id);
      const event = parseTestRunEvent(req.body?.event_id);
      const limit = parseTestRunLimit(req.body?.limit);
      const data = await callRpc(req, 'workflow_test_run', { p_id: id, p_event: event, p_limit: limit });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });
};
