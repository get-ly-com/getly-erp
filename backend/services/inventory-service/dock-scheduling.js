// Dock scheduling route: POST doors and booking requests, get back placements and unplaced requests.
// Stateless: the plan is computed from the request body. Saving runs is not wired yet (see 6122_dock_scheduling.sql).
const { scheduleDocks } = require('./dock-schedule-calc');
const { sendPlanError } = require('./warehouse-route-errors');

module.exports = (app, { sendError }) => {
  app.post('/warehouse/dock-schedule/plan', (req, res) => {
    try {
      const { doors, bookings } = req.body || {};
      if (!Array.isArray(doors) || !Array.isArray(bookings)) {
        throw new TypeError('doors and bookings must be lists');
      }
      res.json(scheduleDocks(doors, bookings));
    } catch (error) {
      sendPlanError(res, sendError, error);
    }
  });
};
