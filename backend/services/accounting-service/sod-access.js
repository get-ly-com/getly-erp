// Risk-based access / segregation-of-duties (SoD) conflict report (Role-Based Access gap
// register, category 56, MEDIUM priority). Thin route layer over the already-live
// accounting.sod_overview(p_tenant) RPC -- see sod-access-calc.js for what is and is not new.
//
// RLS roles: tenant_members.role is one of owner, admin, accountant, viewer for this tenant
// (enforced by the database, not here). accounting.sod_overview calls accounting.require_member,
// which allows any tenant member (so owner/admin/accountant/viewer, the only roles that exist)
// to read; it also reports can_manage (owner/admin) for rule-editing UI, unchanged here.
//
// Detective only: this route never blocks a payment, bill, journal or vendor edit. It only
// surfaces who currently holds, or has actually exercised, two conflicting financial duties
// (e.g. create-vendor + approve-vendor-payment) so a human can review it -- nothing here
// changes how permissions are enforced elsewhere in the app.
const { summarizeSodReport } = require('./sod-access-calc');

module.exports = function sodAccess(app, { sendError }) {
  const accounting = (req) => req.db.schema('accounting');

  // Full report (duties, rules, every member's duties/overrides, raw conflicts/violations,
  // SOX-style controls and access-review history) straight from accounting.sod_overview.
  app.get('/sod/overview', async (req, res) => {
    try {
      const { data, error } = await accounting(req).rpc('sod_overview', { p_tenant: req.tenantId });
      if (error) throw error;
      res.json(data || {});
    } catch (error) {
      sendError(res, error);
    }
  });

  // Same data, re-ranked by who holds the riskiest duty combinations -- the "highest
  // access-risk combinations" view called for by the gap register item.
  app.get('/sod/conflicts', async (req, res) => {
    try {
      const { data, error } = await accounting(req).rpc('sod_overview', { p_tenant: req.tenantId });
      if (error) throw error;
      res.json(summarizeSodReport(data || {}));
    } catch (error) {
      sendError(res, error);
    }
  });
};
