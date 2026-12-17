// Benefits decision-tree enrolment. Gap register category 16, "Decision tree enrolment": instead of
// showing every plan and tier with no guidance, the employee answers a few plain questions (who needs
// cover, how often they expect to use it, a monthly budget) and gets a ranked recommendation with the
// reasoning spelled out. This is deterministic rules, never a model call -- house convention for
// anything the register calls "AI".
//
// Every rule and every table this file touches already exists live in the database, from an earlier,
// undocumented session: comp.benefit_plans, comp.coverage_tiers, comp.enrollment_windows,
// comp.enrollments, comp.enrollment_dependants, comp.benefit_waivers, comp.dependants and the
// functions comp.bn8113_advise (the decision tree itself), comp.my_benefits, comp.my_enrol,
// comp.my_waive, comp.window_eligible, comp.enrolment_window_save, comp.enrolment_admin,
// comp.enrolment_decide, comp.enrolment_change and comp.save_benefit_plan. Checked live via Supabase
// read-only SQL on 2026-12-17: all nine functions, their RLS and the role check on tenant_members
// (owner/admin/accountant/viewer only) are exactly as comp.require_hr and comp.own_or_payroll expect.
// None of this is in supabase/migrations in this checkout, so the migration that first created it is
// missing from history here -- flagged for a follow-up, not re-created by this file, to avoid
// re-defining a table a sibling wave-12 benefits agent (ERISA / cost-projection / recommendation
// engine) may also be about to touch. No new table, no new migration: this file only adds the route
// layer that was missing for an already-built, already-live feature.
//
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
module.exports = function register(app, { sendError, UUID }) {
  const comp = (req) => req.db.schema('comp');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const uuid = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw badRequest(message);
    return value;
  };

  const COVER = ['me', 'partner', 'children', 'family'];
  const USAGE = ['low', 'medium', 'high'];

  const answers = (body) => {
    const raw = body && typeof body === 'object' ? body : {};
    const cover = raw.cover === undefined || raw.cover === null || raw.cover === '' ? 'me' : String(raw.cover);
    const usage = raw.usage === undefined || raw.usage === null || raw.usage === '' ? 'medium' : String(raw.usage);
    if (!COVER.includes(cover)) throw badRequest(`Choose who needs cover: ${COVER.join(', ')}`);
    if (!USAGE.includes(usage)) throw badRequest(`Choose how often you expect to use it: ${USAGE.join(', ')}`);
    const out = { cover, usage };
    if (raw.budget !== undefined && raw.budget !== null && raw.budget !== '') {
      const budget = Number(raw.budget);
      if (!Number.isFinite(budget) || budget < 0 || budget > 1e7) throw badRequest('Give a monthly budget of zero or more');
      out.budget = budget;
    }
    return out;
  };

  const dependantIds = (value) => {
    if (value === undefined || value === null) return [];
    if (!Array.isArray(value)) throw badRequest('Send dependants as a list of ids');
    return value.map((item) => uuid(item, 'That dependant was not found'));
  };

  // What the question flow needs to render: open windows eligible for this employee, past
  // enrolments, and the dependants already on file (so "who needs cover" can list real people).
  app.get('/benefits/my', async (req, res) => {
    try {
      const { data, error } = await comp(req).rpc('my_benefits', { p_tenant: req.tenantId });
      if (error) throw error;
      res.json(data || { employee: false });
    } catch (error) {
      sendError(res, error);
    }
  });

  // The decision tree itself: given the employee's answers (and their dependants and any open
  // windows, read live by the function), returns a ranked recommendation per open window with the
  // reasoning for each score ("why"), as plain data for the frontend to render as a question flow.
  app.post('/benefits/advise', async (req, res) => {
    try {
      const p_answers = answers(req.body);
      const { data, error } = await comp(req).rpc('bn8113_advise', { p_tenant: req.tenantId, p_answers });
      if (error) throw error;
      res.json(data || { employee: false });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Act on the recommendation: enrol in the window's plan at a tier, optionally with dependants.
  app.post('/benefits/windows/:id/enrol', async (req, res) => {
    try {
      const windowId = uuid(req.params.id, 'That enrolment window was not found');
      const tier = typeof req.body?.tier === 'string' && req.body.tier.trim() ? req.body.tier.trim() : null;
      if (!tier) throw badRequest('Choose a coverage level');
      const deps = dependantIds(req.body?.dependants);
      const { data, error } = await comp(req).rpc('my_enrol', {
        p_tenant: req.tenantId,
        p_window: windowId,
        p_tier: tier,
        p_dependants: deps
      });
      if (error) throw error;
      res.status(201).json({ id: data });
    } catch (error) {
      sendError(res, error);
    }
  });

  // The other branch of the tree: the employee decides not to enrol in this window.
  app.post('/benefits/windows/:id/waive', async (req, res) => {
    try {
      const windowId = uuid(req.params.id, 'That enrolment window was not found');
      const reason = typeof req.body?.reason === 'string' ? req.body.reason : null;
      const { error } = await comp(req).rpc('my_waive', { p_tenant: req.tenantId, p_window: windowId, p_reason: reason });
      if (error) throw error;
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });
};
