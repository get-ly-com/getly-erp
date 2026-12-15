// Project scheduling routes: critical path, PERT, baselines with variance, and resource levelling.
// Works on the existing project module (projects.projects, projects.tasks) plus the inputs in migration 6320.
// The maths lives in ./cpm-calc.js; this file only validates input and talks to the database.
const {
  LINK_TYPES, computeCpm, makeCalendar, addDates, computePert, computeVariance, levelResources,
} = require('./cpm-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const HOURS_PER_DAY = 8;
const MAX_ITEMS = 2000;
const MAX_HOLIDAYS = 1000;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
const notFound = (message) => Object.assign(new Error(message), { status: 404 });
const today = () => new Date().toISOString().slice(0, 10);
const num = (value) => (value === null || value === undefined || value === '' ? null : Number(value));

// Holidays and weekend days come as arrays in a body or comma lists in a query string
function listFrom(value) {
  if (value === undefined || value === null || value === '') return undefined;
  if (Array.isArray(value)) return value;
  return String(value).split(',').map((s) => s.trim()).filter(Boolean);
}

function calendarOptions(source, startDate) {
  const holidays = listFrom(source.holidays) || [];
  if (holidays.length > MAX_HOLIDAYS) throw badRequest(`At most ${MAX_HOLIDAYS} holidays`);
  const weekend = listFrom(source.weekend_days);
  return { startDate, holidays, weekendDays: weekend ? weekend.map(Number) : undefined };
}

function checkDate(value, label) {
  if (value !== undefined && value !== null && !DATE.test(String(value))) throw badRequest(`${label} must be YYYY-MM-DD`);
  return value || null;
}

// Body tasks for the ad hoc calculator: { id, name, duration, optimistic, most_likely, pessimistic, resource, units, predecessors }
function readBodyTasks(body) {
  const { tasks, links } = body;
  if (!Array.isArray(tasks) || tasks.length === 0) throw badRequest('tasks must be a non-empty list');
  if (tasks.length > MAX_ITEMS) throw badRequest(`At most ${MAX_ITEMS} tasks`);
  if (links !== undefined && !Array.isArray(links)) throw badRequest('links must be a list');
  const allLinks = [...(links || [])];
  const mapped = tasks.map((t) => {
    if (!t || typeof t !== 'object') throw badRequest('Each task must be an object');
    (Array.isArray(t.predecessors) ? t.predecessors : []).forEach((p) => {
      const pred = typeof p === 'object' && p !== null ? p : { id: p };
      allLinks.push({ from: pred.id, to: t.id, type: pred.type, lag: pred.lag });
    });
    return {
      id: t.id,
      name: t.name || null,
      duration: num(t.duration ?? t.most_likely),
      optimistic: num(t.optimistic),
      mostLikely: num(t.most_likely),
      pessimistic: num(t.pessimistic),
      resource: t.resource || null,
      units: num(t.units),
    };
  });
  if (allLinks.length > MAX_ITEMS * 4) throw badRequest('Too many links');
  return { tasks: mapped, links: allLinks };
}

const hasEstimates = (tasks) => tasks.some((t) => t.optimistic !== null || t.pessimistic !== null);

// Critical path, dates and (when estimates or a target are given) PERT, in one answer
function buildSchedule(tasks, links, calOptions, targetDate) {
  const cpm = computeCpm(tasks, links);
  const calendar = makeCalendar(calOptions);
  const dated = addDates(cpm, calendar);
  let pert = null;
  if (hasEstimates(tasks) || targetDate) {
    const targetDuration = targetDate ? calendar.workdaysThrough(targetDate) : undefined;
    const result = computePert(tasks, links, { targetDuration });
    pert = {
      expected_duration_days: result.expectedDuration,
      std_dev_days: result.stdDev,
      variance: result.variance,
      critical_path: result.criticalPath,
      expected_finish_date: addDates(result, calendar).finish_date,
      target_date: targetDate || null,
      target_working_days: targetDuration ?? null,
      probability: result.probability,
      tasks: result.tasks.map((t) => ({ id: t.id, optimistic: t.optimistic, most_likely: t.mostLikely, pessimistic: t.pessimistic, expected: t.expected, std_dev: t.stdDev })),
    };
  }
  return { calendar, schedule: { ...dated, links: undefined, order: undefined, pert } };
}

module.exports = function registerProjectSchedule(app, { sendError, UUID }) {
  const db = (req) => req.db.schema('projects');

  // ---------- loading a stored project ----------

  async function loadSource(req, projectId) {
    const { data, error } = await db(req).rpc('schedule_source', { p_tenant: req.tenantId, p_project: projectId });
    if (error) throw error;
    if (!data || !data.project) throw notFound('Project not found');
    return data;
  }

  async function loadInputs(req, projectId) {
    const [plans, links] = await Promise.all([
      db(req).from('schedule_task_plans').select('*').eq('tenant_id', req.tenantId).eq('project_id', projectId),
      db(req).from('schedule_links').select('*').eq('tenant_id', req.tenantId).eq('project_id', projectId),
    ]);
    if (plans.error) throw plans.error;
    if (links.error) throw links.error;
    return { plans: plans.data || [], links: links.data || [] };
  }

  function startDateOf(source) {
    const starts = source.tasks.map((t) => t.start_date).filter(Boolean).sort();
    return source.project.start_date || starts[0] || today();
  }

  // Duration: saved plan, else the task's own start..due span in working days, else its hours, else 1 day
  function durationOf(task, plan, calendar) {
    if (plan && plan.duration_days !== null) return { duration: Number(plan.duration_days), source: 'plan' };
    if (task.start_date && task.due_date && task.due_date >= task.start_date) {
      return { duration: calendar.workdaysBetween(task.start_date, task.due_date) + (calendar.isWorking(task.start_date) ? 1 : 0), source: 'dates' };
    }
    if (Number(task.estimated_hours) > 0) return { duration: Math.ceil(Number(task.estimated_hours) / HOURS_PER_DAY), source: 'hours' };
    return { duration: 1, source: 'default' };
  }

  function toCalcInput(source, inputs, calendar) {
    const plans = new Map(inputs.plans.map((p) => [p.task_id, p]));
    const ids = new Set(source.tasks.map((t) => t.id));
    const tasks = source.tasks.map((t) => {
      const plan = plans.get(t.id);
      const { duration, source: durationSource } = durationOf(t, plan, calendar);
      return {
        id: t.id,
        name: t.title,
        duration,
        duration_source: durationSource,
        optimistic: plan ? num(plan.optimistic_days) : null,
        mostLikely: plan ? num(plan.most_likely_days) : null,
        pessimistic: plan ? num(plan.pessimistic_days) : null,
        resource: plan ? plan.resource_name : null,
        units: plan ? num(plan.resource_units) : null,
      };
    });
    const typed = inputs.links.map((l) => ({ from: l.predecessor_task_id, to: l.successor_task_id, type: l.link_type, lag: Number(l.lag_days) }));
    const seen = new Set(typed.map((l) => `${l.from}>${l.to}`));
    // Existing blocked_by entries count as finish-to-start with no lag unless a typed link replaces them
    source.tasks.forEach((t) => (t.blocked_by || []).forEach((pred) => {
      if (ids.has(pred) && pred !== t.id && !seen.has(`${pred}>${t.id}`)) {
        typed.push({ from: pred, to: t.id, type: 'FS', lag: 0, from_blocked_by: true });
        seen.add(`${pred}>${t.id}`);
      }
    }));
    return { tasks, links: typed };
  }

  async function projectSchedule(req, projectId, options, override) {
    const source = await loadSource(req, projectId);
    if (source.tasks.length === 0) throw badRequest('This project has no tasks to schedule');
    const inputs = override || await loadInputs(req, projectId);
    const calOptions = calendarOptions(options, checkDate(options.start_date, 'start_date') || startDateOf(source));
    const input = toCalcInput(source, inputs, makeCalendar(calOptions));
    const built = buildSchedule(input.tasks, input.links, calOptions, checkDate(options.target_date, 'target_date'));
    const sources = new Map(input.tasks.map((t) => [t.id, t.duration_source]));
    built.schedule.tasks = built.schedule.tasks.map((t) => ({ ...t, duration_source: sources.get(t.id) }));
    return { source, input, calOptions, ...built };
  }

  const checkProjectId = (id) => {
    if (!UUID.test(id || '')) throw notFound('Project not found');
    return id;
  };

  // ---------- ad hoc calculator (static path first) ----------

  app.post('/project-schedule/calc', async (req, res) => {
    try {
      const body = req.body || {};
      const { tasks, links } = readBodyTasks(body);
      const startDate = checkDate(body.start_date, 'start_date') || today();
      const calOptions = calendarOptions(body, startDate);
      const { schedule } = buildSchedule(tasks, links, calOptions, checkDate(body.target_date, 'target_date'));
      let levelling = null;
      if (body.capacities !== undefined) levelling = levelResources(tasks, links, body.capacities);
      res.json({ ...schedule, levelling });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- stored project ----------

  app.get('/project-schedule/projects/:id', async (req, res) => {
    try {
      const projectId = checkProjectId(req.params.id);
      const { source, input, schedule } = await projectSchedule(req, projectId, req.query || {});
      res.json({ project: source.project, links: input.links, ...schedule });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Saves durations, three-point estimates, resources and typed links, after checking they make a valid schedule
  app.post('/project-schedule/projects/:id', async (req, res) => {
    try {
      const projectId = checkProjectId(req.params.id);
      const body = req.body || {};
      const plans = readPlans(body.tasks, req.tenantId, projectId);
      const links = readLinks(body.links, req.tenantId, projectId);
      const current = await loadInputs(req, projectId);
      const merged = mergeInputs(current, plans, links);
      // Throws on an unknown task or a dependency loop before anything is written
      const { source, schedule } = await projectSchedule(req, projectId, body, merged);
      const taskIds = new Set(source.tasks.map((t) => t.id));
      const strangers = [...plans.map((p) => p.task_id), ...(links || []).flatMap((l) => [l.predecessor_task_id, l.successor_task_id])]
        .filter((id) => !taskIds.has(id));
      if (strangers.length) throw badRequest(`Task ${strangers[0]} is not in this project`);
      await saveInputs(req, projectId, plans, links);
      res.json({ project: source.project, ...schedule });
    } catch (error) {
      sendError(res, error);
    }
  });

  function readPlans(tasks, tenantId, projectId) {
    if (tasks === undefined) return [];
    if (!Array.isArray(tasks) || tasks.length > MAX_ITEMS) throw badRequest(`tasks must be a list of at most ${MAX_ITEMS}`);
    return tasks.map((t) => {
      if (!t || !UUID.test(t.task_id || '')) throw badRequest('Each task needs a task_id');
      const values = ['duration_days', 'optimistic_days', 'most_likely_days', 'pessimistic_days'].map((k) => num(t[k]));
      if (values.some((v) => v !== null && (!Number.isFinite(v) || v < 0))) throw badRequest('Durations and estimates must be zero or more working days');
      const [duration, o, m, p] = values;
      if ((o !== null && m !== null && o > m) || (m !== null && p !== null && m > p) || (o !== null && p !== null && o > p)) {
        throw badRequest('Estimates must be optimistic <= most likely <= pessimistic');
      }
      const units = t.resource_units === undefined ? 1 : num(t.resource_units);
      if (units === null || !Number.isFinite(units) || units < 0) throw badRequest('resource_units must be zero or more');
      const resource = t.resource_name ? String(t.resource_name).trim().slice(0, 200) : null;
      return {
        tenant_id: tenantId, project_id: projectId, task_id: t.task_id, duration_days: duration,
        optimistic_days: o, most_likely_days: m, pessimistic_days: p, resource_name: resource || null,
        resource_units: units, updated_at: new Date().toISOString(),
      };
    });
  }

  // links undefined = keep the saved links; an array = replace them all
  function readLinks(links, tenantId, projectId) {
    if (links === undefined) return undefined;
    if (!Array.isArray(links) || links.length > MAX_ITEMS * 4) throw badRequest('links must be a list');
    return links.map((l) => {
      if (!l || !UUID.test(l.predecessor_task_id || '') || !UUID.test(l.successor_task_id || '')) {
        throw badRequest('Each link needs predecessor_task_id and successor_task_id');
      }
      const type = String(l.link_type || 'FS').toUpperCase();
      if (!LINK_TYPES.includes(type)) throw badRequest(`link_type must be one of ${LINK_TYPES.join(', ')}`);
      const lag = l.lag_days === undefined ? 0 : num(l.lag_days);
      if (lag === null || !Number.isFinite(lag) || Math.abs(lag) > 10000) throw badRequest('lag_days must be a number of working days');
      return { tenant_id: tenantId, project_id: projectId, predecessor_task_id: l.predecessor_task_id, successor_task_id: l.successor_task_id, link_type: type, lag_days: lag };
    });
  }

  function mergeInputs(current, plans, links) {
    const byTask = new Map(current.plans.map((p) => [p.task_id, p]));
    plans.forEach((p) => byTask.set(p.task_id, p));
    return { plans: [...byTask.values()], links: links === undefined ? current.links : links };
  }

  async function saveInputs(req, projectId, plans, links) {
    if (plans.length) {
      const { error } = await db(req).from('schedule_task_plans').upsert(plans, { onConflict: 'tenant_id,task_id' });
      if (error) throw error;
    }
    if (links === undefined) return;
    const removed = await db(req).from('schedule_links').delete().eq('tenant_id', req.tenantId).eq('project_id', projectId);
    if (removed.error) throw removed.error;
    if (links.length) {
      const { error } = await db(req).from('schedule_links').insert(links);
      if (error) throw error;
    }
  }

  // ---------- baselines and variance ----------

  app.get('/project-schedule/projects/:id/baselines', async (req, res) => {
    try {
      const projectId = checkProjectId(req.params.id);
      const { data, error } = await db(req).from('schedule_baselines')
        .select('id, name, start_date, finish_date, project_duration_days, holidays, weekend_days, created_by, created_at')
        .eq('tenant_id', req.tenantId).eq('project_id', projectId)
        .order('created_at', { ascending: false });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/project-schedule/projects/:id/baselines', async (req, res) => {
    try {
      const projectId = checkProjectId(req.params.id);
      const body = req.body || {};
      const name = typeof body.name === 'string' && body.name.trim() ? body.name.trim().slice(0, 200) : `Baseline ${today()}`;
      const { calOptions, schedule } = await projectSchedule(req, projectId, body);
      const { data, error } = await db(req).from('schedule_baselines').insert([{
        tenant_id: req.tenantId, project_id: projectId, name,
        start_date: schedule.start_date, finish_date: schedule.finish_date,
        project_duration_days: schedule.projectDuration,
        holidays: calOptions.holidays, weekend_days: calOptions.weekendDays || [0, 6],
        critical_paths: schedule.criticalPaths,
      }]).select();
      if (error) throw error;
      const baseline = data[0];
      const rows = schedule.tasks.map((t) => ({
        tenant_id: req.tenantId, baseline_id: baseline.id, task_id: t.id, name: t.name,
        start_date: t.start_date, finish_date: t.finish_date, duration_days: t.duration,
        total_float_days: t.totalFloat, is_critical: t.critical,
      }));
      const saved = await db(req).from('schedule_baseline_tasks').insert(rows);
      if (saved.error) {
        await db(req).from('schedule_baselines').delete().eq('tenant_id', req.tenantId).eq('id', baseline.id);
        throw saved.error;
      }
      res.status(201).json({ ...baseline, tasks: rows.length });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/project-schedule/projects/:id/variance', async (req, res) => {
    try {
      const projectId = checkProjectId(req.params.id);
      const baselineId = req.query.baseline_id;
      if (baselineId !== undefined && !UUID.test(baselineId)) throw badRequest('Invalid baseline_id');
      let query = db(req).from('schedule_baselines').select('*').eq('tenant_id', req.tenantId).eq('project_id', projectId);
      query = baselineId ? query.eq('id', baselineId) : query.order('created_at', { ascending: false }).limit(1);
      const { data: baselines, error } = await query;
      if (error) throw error;
      if (!baselines || !baselines.length) throw notFound('No baseline saved for this project');
      const baseline = baselines[0];
      const lines = await db(req).from('schedule_baseline_tasks').select('task_id, name, start_date, finish_date')
        .eq('tenant_id', req.tenantId).eq('baseline_id', baseline.id);
      if (lines.error) throw lines.error;

      // Current schedule on the baseline's own calendar so the slip is like for like
      const options = { holidays: baseline.holidays || [], weekend_days: baseline.weekend_days || [0, 6], start_date: req.query.start_date };
      const { calendar, schedule } = await projectSchedule(req, projectId, options);
      const report = computeVariance({ finish_date: baseline.finish_date, tasks: lines.data || [] }, schedule, calendar);
      res.json({ baseline: { id: baseline.id, name: baseline.name, created_at: baseline.created_at }, ...report });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- resource levelling ----------

  app.post('/project-schedule/projects/:id/level', async (req, res) => {
    try {
      const projectId = checkProjectId(req.params.id);
      const body = req.body || {};
      if (!body.capacities || typeof body.capacities !== 'object' || Array.isArray(body.capacities)) {
        throw badRequest('capacities must be an object like { "crane": 1 }');
      }
      const { input, calendar } = await projectSchedule(req, projectId, body);
      const result = levelResources(input.tasks, input.links, body.capacities);
      const finishOf = (es, ef) => (ef - es <= 0 ? calendar.dateAt(es) : calendar.dateAt(ef - 1));
      res.json({
        ...result,
        leveled_finish_date: finishOf(0, result.leveledDuration),
        tasks: result.tasks.map((t) => ({
          ...t,
          leveled_start_date: calendar.dateAt(t.leveled_es),
          leveled_finish_date: finishOf(t.leveled_es, t.leveled_ef),
        })),
      });
    } catch (error) {
      sendError(res, error);
    }
  });
};
