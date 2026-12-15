// Cross-docking route: POST a list of inbound receipt lines and open outbound lines, get back the plan.
// Stateless: the plan is computed from the request body. Saving runs is not wired yet (see 6120_cross_docking.sql).
const { planCrossDock } = require('./cross-dock-calc');
const { sendPlanError } = require('./warehouse-route-errors');

module.exports = (app, { sendError }) => {
  app.post('/warehouse/cross-dock/plan', (req, res) => {
    try {
      const { inbound, outbound } = req.body || {};
      if (!Array.isArray(inbound) || !Array.isArray(outbound)) {
        throw new TypeError('inbound and outbound must be lists of lines');
      }
      res.json(planCrossDock(inbound, outbound));
    } catch (error) {
      sendPlanError(res, sendError, error);
    }
  });
};
