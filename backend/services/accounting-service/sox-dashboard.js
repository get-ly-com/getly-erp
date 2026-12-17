// SOX analytics dashboard route: a single read-only rollup across every SOX control for the tenant.
// Aggregation rules live in ./sox-dashboard-calc.js; this file only loads the rows and validates input.
// Read-only: no new tables, no writes. Companion to ./sox-controls.js (per-control detail) and
// ./audit-sampling.js (engagement sampling), which this does not duplicate.
const { buildDashboard, OVERDUE_DAYS } = require('./sox-dashboard-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const DEFAULT_WINDOW_DAYS = 89; // a trailing 90-day window when no period is given
const MAX_OVERDUE_DAYS = Math.max(...Object.values(OVERDUE_DAYS)); // longest cadence (annually)

const today = () => new Date().toISOString().slice(0, 10);
const addDays = (iso, days) => new Date(Date.parse(`${iso}T00:00:00Z`) + days * 86400000).toISOString().slice(0, 10);

module.exports = function registerSoxDashboard(app, { sendError }) {
  const schema = (req) => req.db.schema('compliance');
  const controls = (req) => schema(req).from('sox_controls');
  const runs = (req) => schema(req).from('sox_test_runs');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const resolvePeriod = (req) => {
    const { period_start: start, period_end: end } = req.query || {};
    if (!start && !end) {
      const end2 = today();
      return { start: addDays(end2, -DEFAULT_WINDOW_DAYS), end: end2 };
    }
    if (!start || !end) throw badRequest('Give both period_start and period_end, or neither');
    if (!DATE.test(start) || !DATE.test(end)) throw badRequest('period_start and period_end must be YYYY-MM-DD');
    if (end < start) throw badRequest('period_end must be on or after period_start');
    return { start, end };
  };

  // Test runs that could matter to this dashboard: the requested period, the trend's lookback window
  // before it (same length again), and far enough back to tell whether the slowest-cadence control
  // (annual) has ever been tested recently — whichever of those reaches furthest back.
  const runsWindow = (period) => {
    const lengthDays = Math.max(
      1,
      Math.round((Date.parse(period.end) - Date.parse(period.start)) / 86400000),
    );
    const lookback = Math.max(lengthDays * 2 + 1, MAX_OVERDUE_DAYS + 30);
    return { from: addDays(period.end, -lookback), to: period.end };
  };

  app.get('/sox-controls/dashboard', async (req, res) => {
    try {
      const period = resolvePeriod(req);
      const window = runsWindow(period);

      const [controlsResult, runsResult] = await Promise.all([
        controls(req).select('id, code, name, process, control_type, frequency, owner_role, owner_name, status, created_at')
          .eq('tenant_id', req.tenantId),
        runs(req).select('id, control_id, result, tested_at')
          .eq('tenant_id', req.tenantId)
          .gte('tested_at', window.from).lte('tested_at', window.to),
      ]);
      if (controlsResult.error) throw controlsResult.error;
      if (runsResult.error) throw runsResult.error;

      const dashboard = buildDashboard({
        controls: controlsResult.data || [],
        runs: runsResult.data || [],
        period,
      });
      res.json(dashboard);
    } catch (error) {
      sendError(res, error);
    }
  });
};
