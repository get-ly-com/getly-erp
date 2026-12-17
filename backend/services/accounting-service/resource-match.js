// Person-level resource matching and portfolio allocation routes. A person-aware layer on top of
// project-schedule.js's own resource LEVELLING (anonymous capacity units); this never touches that
// module's tables. Reuses hr.competencies / hr.competency_assessments for skill levels and
// projects.tasks (assignees, estimated_hours, done_at) for who is already booked, and how much.
// The maths lives in ./resource-match-calc.js; this file only validates input and talks to the database.
// projects.tasks and projects.projects have no direct table grants (see migration 6320's note), so the
// two read paths below go through the SECURITY DEFINER functions added in migration 6380.
const calc = require('./resource-match-calc');

const MAX_REQUIREMENTS = 20;
const MAX_PEOPLE = 5000;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
const notFound = (message) => Object.assign(new Error(message), { status: 404 });

module.exports = function registerResourceMatch(app, { sendError, UUID }) {
  const projects = (req) => req.db.schema('projects');
  const hr = (req) => req.db.schema('hr');

  const pathId = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw notFound(message);
    return value;
  };

  const bodyId = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw badRequest(message);
    return value;
  };

  const rows = async (query) => {
    const { data, error } = await query;
    if (error) throw error;
    return data || [];
  };

  async function loadTask(req, taskId) {
    const { data, error } = await projects(req).rpc('resource_match_task_source', { p_tenant: req.tenantId, p_task: taskId });
    if (error) throw error;
    if (!data) throw notFound('Task not found');
    return data;
  }

  async function loadOpenWorkload(req) {
    const { data, error } = await projects(req).rpc('resource_open_workload', { p_tenant: req.tenantId });
    if (error) throw error;
    return data || [];
  }

  async function loadRequirements(req, taskId) {
    return rows(projects(req).from('task_skill_requirements')
      .select('competency_id, min_level, competency:competencies(id, name)')
      .eq('tenant_id', req.tenantId).eq('task_id', taskId));
  }

  const asRequirement = (row) => ({ competency_id: row.competency_id, min_level: row.min_level, competency_name: row.competency?.name || null });

  // Current staff: everyone with an hr.employees row linked to a sign-in (user_id), the id tasks.assignees holds
  async function loadPeople(req) {
    return rows(hr(req).from('employees').select('id, user_id, first_name, last_name, job_title')
      .eq('tenant_id', req.tenantId).not('user_id', 'is', null)
      .or('end_date.is.null').limit(MAX_PEOPLE))
      .then((people) => people.map((p) => ({
        user_id: p.user_id,
        employee_id: p.id,
        name: [p.first_name, p.last_name].filter(Boolean).join(' '),
        job_title: p.job_title || null
      })));
  }

  async function loadLevelsByEmployee(req, employeeIds) {
    if (!employeeIds.length) return new Map();
    const assessments = await rows(hr(req).from('competency_assessments')
      .select('employee_id, competency_id, level, assessed_on, created_at')
      .eq('tenant_id', req.tenantId).in('employee_id', employeeIds));
    return calc.latestLevelsByEmployee(assessments);
  }

  // ---------------------------------------------------------------- task skill requirements

  app.get('/resource-match/tasks/:id/requirements', async (req, res) => {
    try {
      const taskId = pathId(req.params.id, 'Task not found');
      await loadTask(req, taskId); // confirms the task is this tenant's own before listing anything
      const requirements = await loadRequirements(req, taskId);
      res.json(requirements.map((row) => ({ ...asRequirement(row), competency_name: row.competency?.name || null })));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Replace the full requirement list for one task: { requirements: [{ competency_id, min_level }] }
  app.put('/resource-match/tasks/:id/requirements', async (req, res) => {
    try {
      const taskId = pathId(req.params.id, 'Task not found');
      const task = await loadTask(req, taskId);
      const list = (req.body || {}).requirements;
      if (!Array.isArray(list) || list.length > MAX_REQUIREMENTS) throw badRequest(`Send up to ${MAX_REQUIREMENTS} skill requirements`);
      const requirements = [...new Map(list.map((item) => [bodyId(item?.competency_id, 'Choose a competency'), {
        tenant_id: req.tenantId,
        project_id: task.project_id,
        task_id: taskId,
        competency_id: item.competency_id,
        min_level: calc.validateLevel(item.min_level, 'min_level goes from 1 to 5')
      }])).values()];
      const { error: deleteError } = await projects(req).from('task_skill_requirements').delete()
        .eq('tenant_id', req.tenantId).eq('task_id', taskId);
      if (deleteError) throw deleteError;
      const saved = requirements.length
        ? await rows(projects(req).from('task_skill_requirements').insert(requirements).select('competency_id, min_level, competency:competencies(id, name)'))
        : [];
      res.json(saved.map((row) => asRequirement(row)));
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- candidates for one task

  // Ranked people for one task, by skill match (hr.competency_assessments) and by who is freer right now
  app.get('/resource-match/tasks/:id/candidates', async (req, res) => {
    try {
      const taskId = pathId(req.params.id, 'Task not found');
      await loadTask(req, taskId);
      const [requirementRows, people, openTasks] = await Promise.all([
        loadRequirements(req, taskId),
        loadPeople(req),
        loadOpenWorkload(req)
      ]);
      const requirements = requirementRows.map(asRequirement);
      const levelsByEmployee = await loadLevelsByEmployee(req, people.map((p) => p.employee_id));
      const workload = calc.workloadByPerson(openTasks);
      const ranked = calc.rankCandidates({
        requirements, people, levelsByEmployee, workload,
        weeklyCapacityHours: req.query.weekly_capacity_hours, limit: req.query.limit
      });
      res.json({ task_id: taskId, requirements, candidates: ranked });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- portfolio allocation report

  // Who is over-allocated or under-utilized right now, across every open task in every active project
  app.get('/resource-match/portfolio', async (req, res) => {
    try {
      const [people, openTasks] = await Promise.all([loadPeople(req), loadOpenWorkload(req)]);
      const report = calc.portfolioReport({ people, openTasks, weeklyCapacityHours: req.query.weekly_capacity_hours });
      res.json(report);
    } catch (error) {
      sendError(res, error);
    }
  });
};
