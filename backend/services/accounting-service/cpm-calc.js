// Project scheduling maths. Pure functions, no database, no AI.
// - computeCpm: critical path method on working-day offsets (FS/SS/FF/SF links with lag, negative lag allowed)
// - makeCalendar / addDates: working day offsets to dates (weekends and holidays skipped)
// - computePert / normalCdf: three-point estimates and the chance of finishing by a target
// - computeVariance: baseline versus current start and finish slip
// - levelResources: serial levelling against a daily capacity per resource
// Time model: a task with early start ES and duration d occupies working days ES .. ES+d-1 and EF = ES + d.

const LINK_TYPES = ['FS', 'SS', 'FF', 'SF'];
const EPSILON = 1e-9;
const MAX_PATHS = 50;
const MAX_TASKS = 5000;
const MAX_LEVEL_HORIZON = 100000;
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const DAY_MS = 86400000;

const invalid = (message) => Object.assign(new Error(message), { code: 'INVALID', status: 400 });

const isNumber = (value) => typeof value === 'number' && Number.isFinite(value);
const round = (value) => Math.round(value * 1e6) / 1e6;

// ---------- input normalisation ----------

function normaliseTasks(tasks) {
  if (!Array.isArray(tasks) || tasks.length === 0) throw invalid('At least one task is needed');
  if (tasks.length > MAX_TASKS) throw invalid(`At most ${MAX_TASKS} tasks can be scheduled at once`);
  const seen = new Set();
  return tasks.map((task) => {
    const id = task && task.id != null ? String(task.id) : '';
    if (!id) throw invalid('Every task needs an id');
    if (seen.has(id)) throw invalid(`Task id ${id} is used twice`);
    seen.add(id);
    const duration = Number(task.duration);
    if (!isNumber(duration) || duration < 0) throw invalid(`Task ${id} needs a duration of zero or more working days`);
    return { ...task, id, duration };
  });
}

function normaliseLinks(links, ids) {
  if (links == null) return [];
  if (!Array.isArray(links)) throw invalid('Links must be a list');
  return links.map((link) => {
    const from = link && link.from != null ? String(link.from) : '';
    const to = link && link.to != null ? String(link.to) : '';
    const type = String((link && link.type) || 'FS').toUpperCase();
    const lag = link && link.lag != null ? Number(link.lag) : 0;
    if (!ids.has(from) || !ids.has(to)) throw invalid(`Link ${from} -> ${to} names a task that is not in the schedule`);
    if (from === to) throw invalid(`Task ${from} cannot depend on itself`);
    if (!LINK_TYPES.includes(type)) throw invalid(`Link type must be one of ${LINK_TYPES.join(', ')}`);
    if (!isNumber(lag)) throw invalid(`Link ${from} -> ${to} needs a numeric lag`);
    return { from, to, type, lag };
  });
}

// ---------- topological order and cycle detection ----------

function findCycle(remaining, successors) {
  const state = new Map();
  const stack = [];
  const visit = (id) => {
    state.set(id, 'open');
    stack.push(id);
    for (const link of successors.get(id)) {
      if (!remaining.has(link.to)) continue;
      if (state.get(link.to) === 'open') return stack.slice(stack.indexOf(link.to));
      if (!state.has(link.to)) {
        const found = visit(link.to);
        if (found) return found;
      }
    }
    stack.pop();
    state.set(id, 'done');
    return null;
  };
  for (const id of remaining) {
    if (!state.has(id)) {
      const found = visit(id);
      if (found) return found;
    }
  }
  return [...remaining];
}

function topologicalOrder(tasks, successors, predecessors) {
  const indegree = new Map(tasks.map((t) => [t.id, predecessors.get(t.id).length]));
  const queue = tasks.filter((t) => indegree.get(t.id) === 0).map((t) => t.id);
  const order = [];
  while (queue.length) {
    const id = queue.shift();
    order.push(id);
    for (const link of successors.get(id)) {
      indegree.set(link.to, indegree.get(link.to) - 1);
      if (indegree.get(link.to) === 0) queue.push(link.to);
    }
  }
  if (order.length < tasks.length) {
    const remaining = new Set(tasks.map((t) => t.id).filter((id) => !order.includes(id)));
    const cycle = findCycle(remaining, successors);
    throw Object.assign(new Error(`Dependency loop: ${cycle.join(' -> ')} -> ${cycle[0]}`), { code: 'CYCLE', status: 400, cycle });
  }
  return order;
}

function buildGraph(tasks, links) {
  const successors = new Map(tasks.map((t) => [t.id, []]));
  const predecessors = new Map(tasks.map((t) => [t.id, []]));
  links.forEach((link) => {
    successors.get(link.from).push(link);
    predecessors.get(link.to).push(link);
  });
  return { successors, predecessors };
}

// ---------- link arithmetic ----------

// Earliest start a link allows for its successor
function earliestStartFrom(link, pred, succDuration) {
  if (link.type === 'FS') return pred.ef + link.lag;
  if (link.type === 'SS') return pred.es + link.lag;
  if (link.type === 'FF') return pred.ef + link.lag - succDuration;
  return pred.es + link.lag - succDuration; // SF
}

// Latest finish a link allows for its predecessor
function latestFinishFrom(link, succ, predDuration) {
  if (link.type === 'FS') return succ.ls - link.lag;
  if (link.type === 'SS') return succ.ls - link.lag + predDuration;
  if (link.type === 'FF') return succ.lf - link.lag;
  return succ.lf - link.lag + predDuration; // SF
}

// Room on a link before the predecessor would push the successor (early dates)
function linkSlack(link, pred, succ) {
  if (link.type === 'FS') return succ.es - link.lag - pred.ef;
  if (link.type === 'SS') return succ.es - link.lag - pred.es;
  if (link.type === 'FF') return succ.ef - link.lag - pred.ef;
  return succ.ef - link.lag - pred.es; // SF
}

// ---------- critical path method ----------

function forwardPass(order, byId, predecessors) {
  order.forEach((id) => {
    const task = byId.get(id);
    const starts = predecessors.get(id).map((link) => earliestStartFrom(link, byId.get(link.from), task.duration));
    task.es = Math.max(0, ...starts);
    task.ef = task.es + task.duration;
  });
}

function backwardPass(order, byId, successors, projectDuration) {
  [...order].reverse().forEach((id) => {
    const task = byId.get(id);
    const finishes = successors.get(id).map((link) => latestFinishFrom(link, byId.get(link.to), task.duration));
    task.lf = Math.min(projectDuration, ...finishes);
    task.ls = task.lf - task.duration;
  });
}

function criticalPaths(order, byId, successors, predecessors) {
  const drives = (link) => byId.get(link.from).critical && byId.get(link.to).critical
    && Math.abs(linkSlack(link, byId.get(link.from), byId.get(link.to))) < EPSILON;
  const starts = order.filter((id) => byId.get(id).critical && !predecessors.get(id).some(drives));
  const paths = [];
  const walk = (id, path) => {
    if (paths.length >= MAX_PATHS) return;
    const next = successors.get(id).filter(drives);
    if (next.length === 0) {
      if (Math.abs(byId.get(id).lf - byId.get(id).ef) < EPSILON) paths.push(path);
      return;
    }
    next.forEach((link) => walk(link.to, [...path, link.to]));
  };
  starts.forEach((id) => walk(id, [id]));
  return paths;
}

function computeCpm(rawTasks, rawLinks) {
  const tasks = normaliseTasks(rawTasks);
  const links = normaliseLinks(rawLinks, new Set(tasks.map((t) => t.id)));
  const { successors, predecessors } = buildGraph(tasks, links);
  const order = topologicalOrder(tasks, successors, predecessors);
  const byId = new Map(tasks.map((t) => [t.id, { id: t.id, name: t.name || null, duration: t.duration }]));

  forwardPass(order, byId, predecessors);
  const projectDuration = Math.max(...[...byId.values()].map((t) => t.ef));
  backwardPass(order, byId, successors, projectDuration);

  byId.forEach((task) => {
    const slacks = successors.get(task.id).map((link) => linkSlack(link, task, byId.get(link.to)));
    task.totalFloat = round(task.ls - task.es);
    task.freeFloat = round(Math.min(projectDuration - task.ef, ...slacks, task.totalFloat));
    task.critical = Math.abs(task.totalFloat) < EPSILON;
    task.milestone = task.duration === 0;
  });

  return {
    projectDuration: round(projectDuration),
    order,
    links,
    tasks: tasks.map((t) => byId.get(t.id)),
    criticalPaths: criticalPaths(order, byId, successors, predecessors),
  };
}

// ---------- calendar ----------

const parseDate = (value, label) => {
  if (typeof value !== 'string' || !DATE.test(value)) throw invalid(`${label} must be YYYY-MM-DD`);
  const time = Date.parse(`${value}T00:00:00Z`);
  if (Number.isNaN(time) || new Date(time).toISOString().slice(0, 10) !== value) throw invalid(`${label} is not a real date`);
  return time;
};
const formatDate = (time) => new Date(time).toISOString().slice(0, 10);

function makeCalendar({ startDate, holidays = [], weekendDays = [0, 6] } = {}) {
  const start = parseDate(startDate, 'Start date');
  if (!Array.isArray(holidays)) throw invalid('Holidays must be a list of dates');
  if (!Array.isArray(weekendDays) || weekendDays.some((d) => !Number.isInteger(d) || d < 0 || d > 6)) {
    throw invalid('Weekend days must be numbers 0 (Sunday) to 6 (Saturday)');
  }
  if (new Set(weekendDays).size >= 7) throw invalid('At least one day of the week must be a working day');
  const holidaySet = new Set(holidays.map((h) => formatDate(parseDate(h, 'Holiday'))));
  const weekend = new Set(weekendDays);
  const isWorking = (time) => !weekend.has(new Date(time).getUTCDay()) && !holidaySet.has(formatDate(time));
  const nextWorking = (time) => {
    let t = time;
    while (!isWorking(t)) t += DAY_MS;
    return t;
  };
  const first = nextWorking(start);
  const cache = [first];

  const dateAt = (offset) => {
    const n = Math.max(0, Math.floor(offset));
    while (cache.length <= n) cache.push(nextWorking(cache[cache.length - 1] + DAY_MS));
    return formatDate(cache[n]);
  };
  // Working days in (from, to]; negative when to is before from
  const workdaysBetween = (from, to) => {
    const a = parseDate(from, 'Date');
    const b = parseDate(to, 'Date');
    const [lo, hi, sign] = a <= b ? [a, b, 1] : [b, a, -1];
    let count = 0;
    for (let t = lo + DAY_MS; t <= hi; t += DAY_MS) if (isWorking(t)) count += 1;
    return sign * count;
  };
  // Working days from the first working day through the given date, inclusive
  const workdaysThrough = (date) => {
    const t = parseDate(date, 'Date');
    if (t < first) return 0;
    return workdaysBetween(formatDate(first), date) + 1;
  };
  return { startDate: formatDate(first), dateAt, workdaysBetween, workdaysThrough, isWorking: (d) => isWorking(parseDate(d, 'Date')) };
}

const finishDate = (calendar, es, ef) => (ef - es <= 0 ? calendar.dateAt(es) : calendar.dateAt(Math.ceil(ef) - 1));

function addDates(result, calendar) {
  const tasks = result.tasks.map((t) => ({
    ...t,
    start_date: calendar.dateAt(t.es),
    finish_date: finishDate(calendar, t.es, t.ef),
    late_start_date: calendar.dateAt(t.ls),
    late_finish_date: finishDate(calendar, t.ls, t.lf),
  }));
  return {
    ...result,
    tasks,
    start_date: calendar.startDate,
    finish_date: finishDate(calendar, 0, result.projectDuration),
  };
}

// ---------- PERT ----------

// Standard normal CDF via the Abramowitz and Stegun 7.1.26 erf approximation (error under 1.5e-7)
function normalCdf(z) {
  const x = Math.abs(z) / Math.SQRT2;
  const t = 1 / (1 + 0.3275911 * x);
  const poly = t * (0.254829592 + t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))));
  const erf = 1 - poly * Math.exp(-x * x);
  return z >= 0 ? 0.5 * (1 + erf) : 0.5 * (1 - erf);
}

function threePoint(task) {
  const fallback = task.duration != null ? Number(task.duration) : undefined;
  const o = task.optimistic != null ? Number(task.optimistic) : fallback;
  const m = task.mostLikely != null ? Number(task.mostLikely) : fallback;
  const p = task.pessimistic != null ? Number(task.pessimistic) : fallback;
  if (![o, m, p].every((v) => isNumber(v) && v >= 0)) throw invalid(`Task ${task.id} needs optimistic, most likely and pessimistic estimates of zero or more`);
  if (!(o <= m && m <= p)) throw invalid(`Task ${task.id} estimates must be optimistic <= most likely <= pessimistic`);
  return { o, m, p, expected: (o + 4 * m + p) / 6, sd: (p - o) / 6 };
}

function computePert(rawTasks, rawLinks, { targetDuration } = {}) {
  if (!Array.isArray(rawTasks)) throw invalid('Tasks must be a list');
  const estimates = new Map(rawTasks.map((t) => [String(t && t.id), threePoint(t || {})]));
  const cpm = computeCpm(rawTasks.map((t) => ({ ...t, duration: estimates.get(String(t.id)).expected })), rawLinks);
  const pathVariance = (path) => path.reduce((sum, id) => sum + estimates.get(id).sd ** 2, 0);
  // Of several critical paths, the one with the widest spread is the riskiest
  const criticalPath = [...cpm.criticalPaths].sort((a, b) => pathVariance(b) - pathVariance(a))[0] || [];
  const variance = pathVariance(criticalPath);
  const stdDev = Math.sqrt(variance);
  const expectedDuration = cpm.projectDuration;

  let probability = null;
  if (isNumber(targetDuration)) {
    if (stdDev < EPSILON) probability = targetDuration + EPSILON >= expectedDuration ? 1 : 0;
    else probability = round(normalCdf((targetDuration - expectedDuration) / stdDev));
  }
  return {
    ...cpm,
    tasks: cpm.tasks.map((t) => {
      const e = estimates.get(t.id);
      return { ...t, optimistic: e.o, mostLikely: e.m, pessimistic: e.p, expected: round(e.expected), stdDev: round(e.sd) };
    }),
    expectedDuration,
    criticalPath,
    variance: round(variance),
    stdDev: round(stdDev),
    targetDuration: isNumber(targetDuration) ? targetDuration : null,
    probability,
  };
}

// ---------- baseline variance ----------

function varianceRow(base, now, calendar) {
  const startSlip = (Date.parse(now.start_date) - Date.parse(base.start_date)) / DAY_MS;
  const finishSlip = (Date.parse(now.finish_date) - Date.parse(base.finish_date)) / DAY_MS;
  const finishSlipWorking = calendar.workdaysBetween(base.finish_date, now.finish_date);
  let status = 'on_track';
  if (finishSlipWorking > 0) status = 'late';
  else if (finishSlipWorking < 0) status = 'early';
  return {
    baseline_start: base.start_date,
    baseline_finish: base.finish_date,
    current_start: now.start_date,
    current_finish: now.finish_date,
    start_slip_days: startSlip,
    finish_slip_days: finishSlip,
    start_slip_working_days: calendar.workdaysBetween(base.start_date, now.start_date),
    finish_slip_working_days: finishSlipWorking,
    status,
  };
}

function computeVariance(baseline, current, calendar) {
  const baseTasks = new Map((baseline.tasks || []).map((t) => [String(t.task_id), t]));
  const nowTasks = new Map((current.tasks || []).map((t) => [String(t.id), t]));
  const rows = [];
  baseTasks.forEach((base, id) => {
    const now = nowTasks.get(id);
    if (!now) rows.push({ task_id: id, baseline_start: base.start_date, baseline_finish: base.finish_date, status: 'removed' });
    else rows.push({ task_id: id, name: now.name || base.name || null, ...varianceRow(base, now, calendar) });
  });
  nowTasks.forEach((now, id) => {
    if (!baseTasks.has(id)) rows.push({ task_id: id, name: now.name || null, current_start: now.start_date, current_finish: now.finish_date, status: 'added' });
  });
  const slip = baseline.finish_date && current.finish_date
    ? calendar.workdaysBetween(baseline.finish_date, current.finish_date) : null;
  return {
    baseline_finish: baseline.finish_date || null,
    current_finish: current.finish_date || null,
    project_finish_slip_working_days: slip,
    late_tasks: rows.filter((r) => r.status === 'late').length,
    tasks: rows,
  };
}

// ---------- resource levelling ----------

function usageProfile(placed, demand) {
  const usage = new Map();
  placed.forEach(({ id, start, duration }) => {
    const need = demand.get(id);
    if (!need) return;
    const days = usage.get(need.resource) || new Map();
    for (let d = start; d < start + duration; d += 1) days.set(d, (days.get(d) || 0) + need.units);
    usage.set(need.resource, days);
  });
  return usage;
}

function overallocations(usage, capacities) {
  const out = [];
  usage.forEach((days, resource) => {
    const cap = capacities[resource];
    if (!isNumber(cap)) return;
    [...days.entries()].sort((a, b) => a[0] - b[0]).forEach(([day, used]) => {
      if (used > cap + EPSILON) out.push({ resource, day, used: round(used), capacity: cap });
    });
  });
  return out;
}

function readDemand(tasks, capacities) {
  const demand = new Map();
  tasks.forEach((task) => {
    if (!task.resource) return;
    const units = task.units == null ? 1 : Number(task.units);
    if (!isNumber(units) || units < 0) throw invalid(`Task ${task.id} needs resource units of zero or more`);
    const resource = String(task.resource);
    if (isNumber(capacities[resource]) && units > 0) demand.set(String(task.id), { resource, units });
  });
  return demand;
}

function fits(usage, need, start, duration, capacities) {
  if (!need || duration === 0) return true;
  const days = usage.get(need.resource) || new Map();
  for (let d = start; d < start + duration; d += 1) {
    if ((days.get(d) || 0) + need.units > capacities[need.resource] + EPSILON) return false;
  }
  return true;
}

function book(usage, need, start, duration) {
  if (!need) return;
  const days = usage.get(need.resource) || new Map();
  for (let d = start; d < start + duration; d += 1) days.set(d, (days.get(d) || 0) + need.units);
  usage.set(need.resource, days);
}

function validateCapacities(capacities) {
  if (!capacities || typeof capacities !== 'object' || Array.isArray(capacities)) throw invalid('Capacities must be an object of resource: units per day');
  Object.entries(capacities).forEach(([name, cap]) => {
    if (!isNumber(cap) || cap < 0) throw invalid(`Capacity for ${name} must be zero or more`);
  });
}

function levelResources(rawTasks, rawLinks, capacities) {
  validateCapacities(capacities);
  const cpm = computeCpm(rawTasks.map((t) => ({ ...t, duration: Math.ceil(Number(t.duration)) })), rawLinks);
  const demand = readDemand(rawTasks, capacities);
  const { predecessors } = buildGraph(cpm.tasks, cpm.links);
  const base = new Map(cpm.tasks.map((t) => [t.id, t]));
  const placed = new Map();
  const usage = new Map();
  const cannotFit = [];
  // Most urgent first: earliest start, then least float (critical work keeps its slot), then input order
  const rank = new Map(cpm.order.map((id, i) => [id, i]));
  const priority = (a, b) => base.get(a).es - base.get(b).es || base.get(a).totalFloat - base.get(b).totalFloat || rank.get(a) - rank.get(b);

  while (placed.size < cpm.tasks.length) {
    const ready = cpm.tasks.map((t) => t.id)
      .filter((id) => !placed.has(id) && predecessors.get(id).every((l) => placed.has(l.from)))
      .sort(priority);
    const id = ready[0];
    const { duration } = base.get(id);
    const need = demand.get(id);
    const starts = predecessors.get(id).map((l) => earliestStartFrom(l, placed.get(l.from), duration));
    let start = Math.max(0, ...starts);
    if (need && need.units > capacities[need.resource] + EPSILON) cannotFit.push(id);
    else while (!fits(usage, need, start, duration, capacities) && start < MAX_LEVEL_HORIZON) start += 1;
    if (!cannotFit.includes(id)) book(usage, need, start, duration);
    placed.set(id, { es: start, ef: start + duration });
  }

  const leveledDuration = Math.max(...[...placed.values()].map((p) => p.ef));
  const tasks = cpm.tasks.map((t) => {
    const p = placed.get(t.id);
    const delay = p.es - t.es;
    return { ...t, leveled_es: p.es, leveled_ef: p.ef, delay, within_float: delay <= t.totalFloat + EPSILON, resource: demand.get(t.id)?.resource || null };
  });
  const before = usageProfile(cpm.tasks.map((t) => ({ id: t.id, start: t.es, duration: t.duration })), demand);
  const after = usageProfile(tasks.map((t) => ({ id: t.id, start: t.leveled_es, duration: t.duration })), demand);
  return {
    projectDuration: cpm.projectDuration,
    leveledDuration,
    projectDelay: leveledDuration - cpm.projectDuration,
    criticalPaths: cpm.criticalPaths,
    tasks,
    overallocatedBefore: overallocations(before, capacities),
    overallocatedAfter: overallocations(after, capacities),
    cannotFit,
  };
}

module.exports = {
  LINK_TYPES,
  computeCpm,
  makeCalendar,
  addDates,
  normalCdf,
  computePert,
  computeVariance,
  levelResources,
};
