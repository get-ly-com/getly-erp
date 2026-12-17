// Benefits Management gap register (category 16): benefits cost projections. Checked live first
// (see migration 6411's header) - comp.benefit_plans/comp.coverage_tiers/comp.enrollments and the
// rest of the enrollment feature set are already live from a sibling wave-12 agent's "decision tree
// enrollment" work. This file adds the two pieces that were still missing:
//   - GET /benefits-cost/projection: a company-wide budget-planning projection (comp.
//     benefits_cost_projection), open to owners, admins AND accountants (the already-live
//     comp.bn8114_projection is owner/admin only - this is additive, not a replacement for it).
//   - GET /benefits-cost/preview: what a candidate plan/tier choice would cost per paycheck for an
//     employee who has not enrolled yet (comp.benefit_cost_preview) - pure arithmetic, no write.
// Postgres (via the RLS-equivalent role checks inside each SECURITY DEFINER function - see the
// migration) decides who gets data back; this route only validates shape before calling the RPC,
// same convention as every other hr-service route.
const { normalizeMonths, normalizePeriodsPerYear, normalizeDependants, badRequest } = require('./benefits-cost-calc');

module.exports = function register(app, { sendError, UUID }) {
  const comp = (req) => req.db.schema('comp');

  const uuid = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw badRequest(message);
    return value;
  };

  app.get('/benefits-cost/projection', async (req, res) => {
    try {
      const months = normalizeMonths(req.query.months);
      const includePending = req.query.include_pending === 'true';
      const { data, error } = await comp(req).rpc('benefits_cost_projection', {
        p_tenant: req.tenantId,
        p_months: months,
        p_include_pending: includePending,
      });
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/benefits-cost/preview', async (req, res) => {
    try {
      const planId = uuid(req.query.plan_id, 'Choose a plan');
      const employeeId = uuid(req.query.employee_id, 'Choose an employee');
      const tier = req.query.tier === undefined || req.query.tier === '' ? null : String(req.query.tier).trim();
      const periodsPerYear = normalizePeriodsPerYear(req.query.periods_per_year);
      const dependants = normalizeDependants(req.query.dependants);

      const { data, error } = await comp(req).rpc('benefit_cost_preview', {
        p_tenant: req.tenantId,
        p_employee: employeeId,
        p_plan: planId,
        p_tier: tier,
        p_periods_per_year: periodsPerYear,
        p_dependants: dependants,
      });
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });
};
