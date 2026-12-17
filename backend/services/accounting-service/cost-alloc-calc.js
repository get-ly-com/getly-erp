// Cost centre hierarchy and cost allocation maths. Pure functions, no database.
// Money is handled in whole cents; every split uses largest-remainder rounding so totals reconcile to the cent.

const PERCENT_SCALE = 10000; // percentages are kept to 4 decimal places
const FULL_PERCENT = 100 * PERCENT_SCALE;
const METHODS = ['percent', 'driver'];

const invalid = (message) => Object.assign(new Error(message), { status: 400 });

function toCents(value) {
  const number = Number(value);
  if (value === null || value === '' || !Number.isFinite(number)) throw invalid('Amount must be a number');
  const cents = Math.round(Number((Math.abs(number) * 100).toFixed(6)));
  return number < 0 ? -cents : cents;
}

const fromCents = (cents) => cents / 100;

// Split an amount in cents across weights. Floors every share, then gives the leftover cents
// to the largest remainders (ties go to the earlier index), so the parts always sum to the total.
function splitByWeights(totalCents, weights) {
  const weightTotal = weights.reduce((sum, weight) => sum + weight, 0);
  if (!(weightTotal > 0)) throw invalid('Cannot split by weights that add up to zero');
  const sign = totalCents < 0 ? -1 : 1;
  const amount = Math.abs(totalCents);
  const raw = weights.map((weight) => (amount * weight) / weightTotal);
  const parts = raw.map((share) => Math.floor(share));
  let leftover = amount - parts.reduce((sum, part) => sum + part, 0);
  const order = raw
    .map((share, index) => ({ index, remainder: share - parts[index] }))
    .sort((a, b) => b.remainder - a.remainder || a.index - b.index);
  for (let i = 0; leftover > 0; i = (i + 1) % order.length, leftover -= 1) parts[order[i].index] += 1;
  return parts.map((part) => (part === 0 ? 0 : sign * part));
}

const byCode = (a, b) => String(a.code ?? a.id).localeCompare(String(b.code ?? b.id)) || String(a.id).localeCompare(String(b.id));

function indexCentres(centres) {
  const byId = new Map();
  for (const item of centres) {
    if (byId.has(item.id)) throw invalid(`Cost centre ${item.id} is listed twice`);
    byId.set(item.id, item);
  }
  for (const item of centres) {
    if (item.parentId === item.id) throw invalid(`Cost centre ${item.code || item.id} cannot be its own parent (cycle)`);
    if (item.parentId && !byId.has(item.parentId)) throw invalid(`Parent of cost centre ${item.code || item.id} was not found`);
  }
  return byId;
}

// Walk up from every node; reaching a node already on the current path means a cycle.
function assertNoCycle(byId) {
  const done = new Set();
  for (const start of byId.keys()) {
    const path = new Set();
    let current = start;
    while (current && !done.has(current)) {
      if (path.has(current)) throw invalid(`Cost centre tree has a cycle at ${byId.get(current).code || current}`);
      path.add(current);
      current = byId.get(current).parentId || null;
    }
    path.forEach((id) => done.add(id));
  }
}

function buildTree(centres) {
  const byId = indexCentres(centres);
  assertNoCycle(byId);
  const nodes = new Map(centres.map((item) => [item.id, { ...item, children: [] }]));
  const roots = [];
  for (const node of nodes.values()) {
    if (node.parentId) nodes.get(node.parentId).children.push(node);
    else roots.push(node);
  }
  const sortDeep = (list) => {
    list.sort(byCode);
    list.forEach((node) => sortDeep(node.children));
    return list;
  };
  return sortDeep(roots);
}

// True if giving `id` the parent `newParentId` would close a loop.
function wouldCreateCycle(centres, id, newParentId) {
  if (!newParentId) return false;
  if (newParentId === id) return true;
  const parentOf = new Map(centres.map((item) => [item.id, item.parentId || null]));
  const seen = new Set();
  let current = newParentId;
  while (current && !seen.has(current)) {
    if (current === id) return true;
    seen.add(current);
    current = parentOf.get(current) || null;
  }
  return false;
}

// Adds each centre's own cost into every ancestor. `actuals` maps centre id to amount.
function rollUp(centres, actuals = {}) {
  const roots = buildTree(centres);
  const known = new Set(centres.map((item) => item.id));
  const fill = (node) => {
    const ownCents = toCents(actuals[node.id] ?? 0);
    const childCents = node.children.map(fill).reduce((sum, cents) => sum + cents, 0);
    node.own = fromCents(ownCents);
    node.total = fromCents(ownCents + childCents);
    return ownCents + childCents;
  };
  const totalCents = roots.map(fill).reduce((sum, cents) => sum + cents, 0);
  const unassignedCents = Object.entries(actuals)
    .filter(([id]) => !known.has(id))
    .reduce((sum, [, amount]) => sum + toCents(amount ?? 0), 0);
  return { tree: roots, total: fromCents(totalCents), unassigned: fromCents(unassignedCents) };
}

function parseTarget(target, method) {
  if (!target || !target.targetId) throw invalid('Each target needs a cost centre');
  if (method === 'percent') {
    const percent = Number(target.percent);
    if (!Number.isFinite(percent) || percent <= 0 || percent > 100) throw invalid('Each percentage must be more than 0 and at most 100');
    return { targetId: target.targetId, percent, weight: Math.round(percent * PERCENT_SCALE) };
  }
  const driverValue = Number(target.driverValue);
  if (!Number.isFinite(driverValue) || driverValue < 0) throw invalid('Each driver value must be zero or more');
  return { targetId: target.targetId, driverValue, weight: driverValue };
}

// Checks one rule and returns it with a numeric weight on each target.
function validateRule(rule) {
  if (!rule || !rule.sourceId) throw invalid('A rule needs a source cost centre');
  if (!METHODS.includes(rule.method)) throw invalid('Method must be percent or driver');
  if (!Array.isArray(rule.targets) || rule.targets.length === 0) throw invalid('Add at least one target cost centre');
  const targets = rule.targets.map((target) => parseTarget(target, rule.method));
  const seen = new Set();
  for (const target of targets) {
    if (target.targetId === rule.sourceId) throw invalid('A cost centre cannot allocate to itself');
    if (seen.has(target.targetId)) throw invalid('A target cost centre is listed twice');
    seen.add(target.targetId);
  }
  const weightTotal = targets.reduce((sum, target) => sum + target.weight, 0);
  if (rule.method === 'percent' && weightTotal !== FULL_PERCENT) throw invalid('Percentages must add up to exactly 100');
  if (rule.method === 'driver' && !(weightTotal > 0)) throw invalid('Driver values add up to zero, so there is nothing to split by');
  return { ...rule, targets };
}

const bySequence = (a, b) => (a.sequence ?? 0) - (b.sequence ?? 0) || String(a.id).localeCompare(String(b.id));

function orderRules(rules) {
  const ordered = rules.map(validateRule).sort(bySequence);
  const sources = new Set();
  for (const rule of ordered) {
    if (sources.has(rule.sourceId)) throw invalid(`Cost centre ${rule.sourceId} has more than one rule in this run`);
    sources.add(rule.sourceId);
  }
  return ordered;
}

// One step-down step: moves the source's current balance to targets that are not yet closed.
function allocateStep(rule, order, balances, closed) {
  const open = rule.targets.filter((target) => !closed.has(target.targetId));
  const excludedTargets = rule.targets.filter((target) => closed.has(target.targetId)).map((target) => target.targetId);
  if (open.length === 0) throw invalid(`Rule ${rule.name || rule.id} has no target left: all its targets were allocated earlier`);
  if (!(open.reduce((sum, target) => sum + target.weight, 0) > 0)) {
    throw invalid(`Rule ${rule.name || rule.id} has no driver value left on its open targets`);
  }
  const amountCents = balances.get(rule.sourceId) || 0;
  const parts = splitByWeights(amountCents, open.map((target) => target.weight));
  balances.set(rule.sourceId, 0);
  closed.add(rule.sourceId);
  const weightTotal = open.reduce((sum, target) => sum + target.weight, 0);
  const lines = open.map((target, index) => {
    balances.set(target.targetId, (balances.get(target.targetId) || 0) + parts[index]);
    return { targetId: target.targetId, share: target.weight / weightTotal, amount: fromCents(parts[index]), cents: parts[index] };
  });
  return {
    order, ruleId: rule.id, ruleName: rule.name || null, sourceId: rule.sourceId, method: rule.method,
    driverName: rule.driverName || null, amount: fromCents(amountCents), excludedTargets, lines,
  };
}

// Step-down allocation. `costs` maps centre id to its direct cost for the period.
// Rules run by sequence (then id); a centre that has allocated never receives cost back.
function runAllocation({ costs = {}, rules = [] }) {
  const ordered = orderRules(rules);
  const direct = new Map(Object.entries(costs).map(([id, amount]) => [id, toCents(amount ?? 0)]));
  ordered.forEach((rule) => {
    if (!direct.has(rule.sourceId)) direct.set(rule.sourceId, 0);
    rule.targets.forEach((target) => { if (!direct.has(target.targetId)) direct.set(target.targetId, 0); });
  });
  const balances = new Map(direct);
  const closed = new Set();
  const steps = ordered.map((rule, index) => allocateStep(rule, index + 1, balances, closed));

  const received = new Map();
  const sent = new Map();
  steps.forEach((step) => {
    sent.set(step.sourceId, toCents(step.amount));
    step.lines.forEach((line) => received.set(line.targetId, (received.get(line.targetId) || 0) + line.cents));
  });
  const table = [...direct.keys()].sort().map((centreId) => ({
    centreId,
    direct: fromCents(direct.get(centreId)),
    received: fromCents(received.get(centreId) || 0),
    allocatedOut: fromCents(sent.get(centreId) || 0),
    final: fromCents(balances.get(centreId) || 0),
  }));
  const totalCents = [...direct.values()].reduce((sum, cents) => sum + cents, 0);
  const finalCents = [...balances.values()].reduce((sum, cents) => sum + cents, 0);
  steps.forEach((step) => step.lines.forEach((line) => delete line.cents));
  return { steps, table, totalCost: fromCents(totalCents), reconciled: totalCents === finalCents };
}

module.exports = {
  toCents, fromCents, splitByWeights, buildTree, wouldCreateCycle, rollUp, validateRule, runAllocation,
};
