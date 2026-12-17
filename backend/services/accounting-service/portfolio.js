// Portfolio management reporting: resource utilization and project profitability.
// Gap register category 37 "Portfolio Management" was entirely unbuilt. A prior audit found two
// unwired, single-tenant seed drafts in workspace.* (workspace.resource_utilization,
// workspace.project_profitability, 6 rows each, no migration history) that duplicated the real
// project module (projects.*, 46 real projects, real migration history). This file ports the two
// genuinely missing reports into projects.* instead of relying on the retired workspace.* draft,
// which this file never reads from.
//
// projects.projects has no direct table grant (see migration 6320's note in project-schedule.js):
// it and every other read here go through the SECURITY DEFINER functions added in migration 6430,
// which check role access the same way projects.schedule_source() and
// projects.resource_match_task_source() already do. No new table: projects.allocations has 0 rows
// and nothing else in projects.* already tracked utilization or profitability, but the data to
// compute both already exists in projects.time_entries, projects.people and projects.milestones
// (plus accounting.purchase_orders for material cost), so this is a computed read, not a stored one.
// The SQL functions only aggregate; every derived figure (hours_available, utilization %, gross
// profit, margin %, status_health) is computed in ./portfolio-calc.js so the business rule is one
// small, tested, pure function instead of logic buried in SQL.
//
// Financial data: owner, admin and accountant can read these reports; viewer is excluded, the same
// restriction the database itself enforces inside the SQL functions (ERRCODE 42501 if it is not met).
const calc = require('./portfolio-calc');

module.exports = function registerPortfolio(app, { sendError, UUID }) {
  const projects = (req) => req.db.schema('projects');

  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const pathProjectId = (value) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw notFound('Project not found');
    return value;
  };

  const pathUserId = (value) => {
    if (value === undefined || value === null || value === '') return null;
    if (typeof value !== 'string' || !UUID.test(value)) throw calc.badRequest('user_id must be a valid id');
    return value;
  };

  // GET /portfolio/resource-utilization?year=&month=&user_id=
  // Monthly rollup per person: hours available (from projects.people.weekly_hours), billable,
  // internal (non-billable) and unbilled hours, utilization % and the average billed rate per hour
  // -- all read from projects.time_entries. year/month/user_id each narrow the result; omitted, every
  // month on record for every person is returned.
  app.get('/portfolio/resource-utilization', async (req, res) => {
    try {
      const year = calc.parseYear(req.query.year);
      const month = calc.parseMonth(req.query.month);
      const userId = pathUserId(req.query.user_id);
      if (month !== null && year === null) throw calc.badRequest('month needs a year alongside it');

      const { data, error } = await projects(req).rpc('resource_utilization_raw', {
        p_tenant: req.tenantId, p_year: year, p_month: month, p_user: userId
      });
      if (error) throw error;
      res.json({ filters: { year, month, user_id: userId }, rows: calc.buildUtilizationReport(data || []) });
    } catch (error) {
      sendError(res, error);
    }
  });

  // GET /portfolio/profitability/:projectId
  // Revenue (billed time + reached milestones), labor cost (hours * each person's cost_rate),
  // material cost (this project's approved/billed purchase orders), gross profit, margin % and a
  // deterministic status_health. There is no overhead signal anywhere in projects.* today, so
  // total_overhead is always 0 rather than invented.
  app.get('/portfolio/profitability/:projectId', async (req, res) => {
    try {
      const projectId = pathProjectId(req.params.projectId);
      const { data, error } = await projects(req).rpc('project_profitability_raw', {
        p_tenant: req.tenantId, p_project: projectId
      });
      if (error) throw error;
      if (!data) throw notFound('Project not found');
      res.json(calc.buildProfitability(data));
    } catch (error) {
      sendError(res, error);
    }
  });
};
