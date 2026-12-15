// Labour planning: turn pick tasks (standard minutes per zone) into planned hours per zone, then assign
// each task to a worker who has that zone skill and enough hours left. Reports over-capacity and idle time.
// Pure functions only; the database layer lives in labour-plan.js.
//
// Rules:
// - Tasks are placed largest first. Each goes to the skilled worker with the most hours left.
// - A task is never split across workers. If no skilled worker can fit it, it is reported as unassigned.
// - Utilisation (default 1) is the share of each worker's available hours the plan may use,
//   leaving room for breaks, travel and interruptions.

const MINUTES_PER_HOUR = 60;
const MAX_TASK_MINUTES = 24 * MINUTES_PER_HOUR; // one pick task longer than a day is bad input
const HOUR_DECIMALS = 10000;
const HOURS_TOLERANCE = 1e-9; // absorbs float noise such as 0.3 - 0.2 so an exact fit is not rejected

const round = (value) => Math.round(value * HOUR_DECIMALS) / HOUR_DECIMALS;
const compareText = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
const sumBy = (rows, pick) => rows.reduce((total, row) => total + pick(row), 0);
const isMissingId = (value) => value === undefined || value === null || value === '';

function readUtilisation(options) {
  const value = options?.utilisation ?? 1;
  if (!Number.isFinite(value) || value <= 0 || value > 1) {
    throw new TypeError('utilisation must be above 0 and at most 1');
  }
  return value;
}

function taskProblem(task) {
  if (!task || isMissingId(task.id)) return 'missing_id';
  if (typeof task.zone !== 'string' || task.zone.trim() === '') return 'missing_zone';
  if (!Number.isFinite(task.standardMinutes) || task.standardMinutes < 0) return 'invalid_minutes';
  if (task.standardMinutes > MAX_TASK_MINUTES) return 'invalid_minutes';
  return null;
}

function workerProblem(worker, seenIds) {
  if (!worker || isMissingId(worker.id)) return 'missing_id';
  if (seenIds.has(String(worker.id))) return 'duplicate_worker';
  if (!Number.isFinite(worker.hoursAvailable) || worker.hoursAvailable < 0) return 'invalid_hours';
  if (!Array.isArray(worker.zones)) return 'invalid_zones';
  return null;
}

// Tasks with bad input are reported as unassigned so nothing disappears from the plan silently.
function splitTasks(tasks) {
  const unassigned = [];
  const planned = [];
  for (const task of tasks) {
    const reason = taskProblem(task);
    if (reason) {
      unassigned.push({ taskId: task?.id ?? null, zone: typeof task?.zone === 'string' ? task.zone : null, hours: 0, reason });
      continue;
    }
    planned.push({ id: task.id, zone: task.zone.trim(), hours: task.standardMinutes / MINUTES_PER_HOUR });
  }
  return { planned, unassigned };
}

function splitWorkers(workers, utilisation) {
  const issues = [];
  const pool = [];
  const seenIds = new Set();
  for (const worker of workers) {
    const reason = workerProblem(worker, seenIds);
    if (reason) {
      issues.push({ kind: 'worker', id: worker?.id ?? null, reason });
      continue;
    }
    seenIds.add(String(worker.id));
    pool.push({
      id: worker.id,
      hoursAvailable: worker.hoursAvailable,
      capacityHours: worker.hoursAvailable * utilisation,
      zones: new Set(worker.zones.filter((zone) => typeof zone === 'string').map((zone) => zone.trim())),
    });
  }
  return { issues, pool };
}

// Returns the skilled worker with the most hours left, or null when nobody has the zone skill.
function pickWorker(pool, hoursUsed, zone) {
  const skilled = pool.filter((worker) => worker.zones.has(zone));
  if (skilled.length === 0) return null;
  const remaining = (worker) => worker.capacityHours - hoursUsed.get(worker.id);
  return skilled.reduce((best, worker) => (remaining(worker) > remaining(best) ? worker : best));
}

function assignTasks(planned, pool) {
  const hoursUsed = new Map(pool.map((worker) => [worker.id, 0]));
  const assignments = [];
  const unassigned = [];
  const largestFirst = [...planned].sort((a, b) => b.hours - a.hours || compareText(String(a.id), String(b.id)));

  for (const item of largestFirst) {
    const worker = pickWorker(pool, hoursUsed, item.zone);
    if (!worker) {
      unassigned.push({ taskId: item.id, zone: item.zone, hours: item.hours, reason: 'no_skilled_worker' });
      continue;
    }
    const left = worker.capacityHours - hoursUsed.get(worker.id);
    if (item.hours > left + HOURS_TOLERANCE) {
      unassigned.push({ taskId: item.id, zone: item.zone, hours: item.hours, reason: 'over_capacity' });
      continue;
    }
    hoursUsed.set(worker.id, hoursUsed.get(worker.id) + item.hours);
    assignments.push({ taskId: item.id, zone: item.zone, workerId: worker.id, hours: item.hours });
  }
  return { assignments, unassigned, hoursUsed };
}

function zoneSummaries(planned, pool, assignments, unassigned) {
  const zoneNames = [...new Set(planned.map((item) => item.zone))].sort(compareText);
  return zoneNames.map((zone) => {
    const plannedHours = sumBy(planned.filter((item) => item.zone === zone), (item) => item.hours);
    const assignedHours = sumBy(assignments.filter((row) => row.zone === zone), (row) => row.hours);
    const unassignedHours = sumBy(unassigned.filter((row) => row.zone === zone), (row) => row.hours);
    const skilledCapacityHours = sumBy(pool.filter((worker) => worker.zones.has(zone)), (worker) => worker.capacityHours);
    return {
      zone,
      plannedHours: round(plannedHours),
      skilledCapacityHours: round(skilledCapacityHours),
      assignedHours: round(assignedHours),
      unassignedHours: round(unassignedHours),
      overCapacity: unassignedHours > 0,
    };
  });
}

function workerSummaries(pool, hoursUsed) {
  return pool.map((worker) => {
    const assignedHours = hoursUsed.get(worker.id);
    return {
      id: worker.id,
      hoursAvailable: worker.hoursAvailable,
      capacityHours: round(worker.capacityHours),
      assignedHours: round(assignedHours),
      idleHours: round(Math.max(0, worker.capacityHours - assignedHours)),
    };
  });
}

function computeLabourPlan(tasks = [], workers = [], options = {}) {
  const utilisation = readUtilisation(options);
  const { planned, unassigned: invalidTasks } = splitTasks(tasks);
  const { issues, pool } = splitWorkers(workers, utilisation);
  const { assignments, unassigned: notAssigned, hoursUsed } = assignTasks(planned, pool);
  const unassigned = [...invalidTasks, ...notAssigned];

  return {
    zones: zoneSummaries(planned, pool, assignments, unassigned),
    workers: workerSummaries(pool, hoursUsed),
    assignments: assignments.map((row) => ({ ...row, hours: round(row.hours) })),
    unassigned: unassigned.map((row) => ({ ...row, hours: round(row.hours) })),
    issues,
  };
}

module.exports = { computeLabourPlan };
