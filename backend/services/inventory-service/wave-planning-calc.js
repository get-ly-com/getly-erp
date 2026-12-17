// Wave planning: group open sales orders into pick waves by carrier cut-off, then zone, then priority.
// Pure functions only; the database layer lives in wave-planning.js.
//
// Rules:
// - Each wave holds one carrier cut-off and one zone, so pickers stay in one area.
// - Orders are packed in priority order (lower number = more urgent) with no skipping ahead.
// - A non-flagged order (allowSplit not true) always goes whole into one wave.
// - A flagged order fills the free space in the current wave and continues in the next one.

const isCapacity = (value) => Number.isInteger(value) && value >= 1;

function readCapacity(options) {
  if (!isCapacity(options?.maxLines)) throw new TypeError('maxLines must be a whole number of 1 or more');
  if (!isCapacity(options?.maxUnits)) throw new TypeError('maxUnits must be a whole number of 1 or more');
  return { maxLines: options.maxLines, maxUnits: options.maxUnits };
}

const toTime = (value) => {
  if (value === null || value === undefined || value === '') return NaN;
  return new Date(value).getTime();
};

const isBlank = (value) => typeof value !== 'string' || value.trim() === '';

// Returns the reason an order cannot be planned, or null when it can.
function orderProblem(order, seenIds) {
  if (!order || order.id === undefined || order.id === null || order.id === '') return 'missing_id';
  if (seenIds.has(String(order.id))) return 'duplicate_order';
  if (isBlank(order.zone)) return 'missing_zone';
  if (!Number.isFinite(toTime(order.cutOff))) return 'missing_cutoff';
  if (!Number.isFinite(order.priority)) return 'invalid_priority';
  if (!Number.isInteger(order.lines) || order.lines < 0) return 'invalid_lines';
  if (!Number.isFinite(order.units) || order.units < 0) return 'invalid_units';
  if (order.lines === 0 && order.units === 0) return 'empty_order';
  return null;
}

const compareText = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
const byPriorityThenId = (a, b) => a.priority - b.priority || compareText(String(a.id), String(b.id));

// Earliest cut-off first; within a cut-off, zones with the most urgent order first; within a zone, priority order.
function groupForPacking(orders) {
  const byCutOff = new Map();
  for (const order of orders) {
    const cutOffTime = toTime(order.cutOff);
    if (!byCutOff.has(cutOffTime)) byCutOff.set(cutOffTime, new Map());
    const byZone = byCutOff.get(cutOffTime);
    if (!byZone.has(order.zone)) byZone.set(order.zone, []);
    byZone.get(order.zone).push(order);
  }

  return [...byCutOff.entries()]
    .sort(([a], [b]) => a - b)
    .map(([cutOffTime, byZone]) => ({
      cutOffTime,
      zones: [...byZone.entries()]
        .map(([zone, zoneOrders]) => ({ zone, orders: [...zoneOrders].sort(byPriorityThenId) }))
        .sort((a, b) => a.orders[0].priority - b.orders[0].priority || compareText(a.zone, b.zone)),
    }));
}

function openWave(plan, cutOffIso, zone) {
  const wave = { waveNumber: plan.waves.length + 1, cutOff: cutOffIso, zone, priority: Infinity, lines: 0, units: 0, orders: [] };
  plan.waves.push(wave);
  return wave;
}

function addFragment(wave, order, lines, units) {
  wave.orders.push({ orderId: order.id, lines, units, partial: false });
  wave.lines += lines;
  wave.units += units;
  wave.priority = Math.min(wave.priority, order.priority);
}

// A whole order goes into the current wave when it fits, otherwise into a new wave.
function placeWhole(plan, state, order) {
  const wave = state.current;
  const fits = wave && order.lines <= plan.caps.maxLines - wave.lines && order.units <= plan.caps.maxUnits - wave.units;
  if (!fits) state.current = openWave(plan, state.cutOffIso, state.zone);
  addFragment(state.current, order, order.lines, order.units);
}

// Units go with the lines: a fragment takes its share of the order's remaining units (rounded up),
// capped by the free units in the wave, so a fragment never carries lines with no units to pick.
function unitsForLines(remaining, lines, freeUnits) {
  if (remaining.lines === 0) return Math.min(remaining.units, freeUnits);
  const share = Math.ceil((remaining.units * lines) / remaining.lines);
  return Math.min(remaining.units, freeUnits, share);
}

// A flagged order fills whatever space is free, and carries the rest into following waves.
function placeSplit(plan, state, order) {
  let remaining = { lines: order.lines, units: order.units };
  while (remaining.lines > 0 || remaining.units > 0) {
    const wave = state.current;
    const freeLines = wave ? plan.caps.maxLines - wave.lines : 0;
    const freeUnits = wave ? plan.caps.maxUnits - wave.units : 0;
    const full = !wave || (remaining.lines > 0 && freeLines === 0) || (remaining.units > 0 && freeUnits === 0);
    if (full) {
      state.current = openWave(plan, state.cutOffIso, state.zone);
      continue;
    }
    const lines = Math.min(remaining.lines, freeLines);
    const units = unitsForLines(remaining, lines, freeUnits);
    addFragment(wave, order, lines, units);
    remaining = { lines: remaining.lines - lines, units: remaining.units - units };
  }
}

// Marks orders that landed in more than one wave so the picker sees the split.
function markPartials(waves) {
  const waveCounts = new Map();
  for (const wave of waves) {
    for (const row of wave.orders) waveCounts.set(row.orderId, (waveCounts.get(row.orderId) || 0) + 1);
  }
  return waves.map((wave) => ({
    ...wave,
    orders: wave.orders.map((row) => ({ ...row, partial: waveCounts.get(row.orderId) > 1 })),
  }));
}

function validOrders(orders, caps) {
  const leftOut = [];
  const valid = [];
  const seenIds = new Set();
  for (const order of orders) {
    const reason = orderProblem(order, seenIds);
    if (reason) {
      leftOut.push({ orderId: order?.id ?? null, reason });
      continue;
    }
    seenIds.add(String(order.id));
    if (!order.allowSplit && (order.lines > caps.maxLines || order.units > caps.maxUnits)) {
      leftOut.push({ orderId: order.id, reason: 'exceeds_wave_capacity' });
      continue;
    }
    valid.push({ ...order, zone: order.zone.trim() });
  }
  return { leftOut, valid };
}

function computeWaves(orders = [], options) {
  const caps = readCapacity(options);
  const { leftOut, valid } = validOrders(orders, caps);
  const plan = { caps, waves: [] };

  for (const { cutOffTime, zones } of groupForPacking(valid)) {
    const cutOffIso = new Date(cutOffTime).toISOString();
    for (const { zone, orders: zoneOrders } of zones) {
      const state = { current: null, cutOffIso, zone };
      for (const order of zoneOrders) {
        if (order.allowSplit) placeSplit(plan, state, order);
        else placeWhole(plan, state, order);
      }
    }
  }

  return { waves: markPartials(plan.waves), leftOut };
}

module.exports = { computeWaves };
