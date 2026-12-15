// Slotting route: POST SKUs (velocity, size) and pick slots (capacity, distance), get back the plan.
// Stateless: the plan is computed from the request body. Saving runs is not wired yet (see 6121_slotting.sql).
const { planSlotting } = require('./slotting-calc');
const { sendPlanError } = require('./warehouse-route-errors');

module.exports = (app, { sendError }) => {
  app.post('/warehouse/slotting/plan', (req, res) => {
    try {
      const { skus, slots } = req.body || {};
      if (!Array.isArray(skus) || !Array.isArray(slots)) {
        throw new TypeError('skus and slots must be lists');
      }
      res.json(planSlotting(skus, slots));
    } catch (error) {
      sendPlanError(res, sendError, error);
    }
  });
};
