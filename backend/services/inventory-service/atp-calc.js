// Available-to-promise (ATP) and split-shipment planning. Pure rules, no database and no I/O.
// Dates are ISO days (YYYY-MM-DD). Anything dated before `today` (overdue receipts or commitments) counts as today.
//
// ATP: a quantity can be promised on day D only if, from D onwards, the projected free stock never drops below
// that quantity. That keeps the promise from starving a committed order that is due later.
// If the full quantity never becomes free, the largest quantity that can be promised is offered, with its date.
//
// Split: committed orders take stock first (earliest due date first). Each order line then takes the earliest
// stock that is available, so every part ships on the day its stock arrives, and a line never gets more than it asked for.

const DAY = /^\d{4}-\d{2}-\d{2}$/;

const userError = (message) => Object.assign(new Error(message), { status: 400 });

const isDay = (value) => {
  if (typeof value !== 'string' || !DAY.test(value)) return false;
  const parsed = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
};

const requireDay = (value, label) => {
  if (!isDay(value)) throw userError(`${label} must be a date like 2026-12-31`);
  return value;
};

const requireAmount = (value, label, { allowZero }) => {
  const floor = allowZero ? 0 : Number.EPSILON;
  if (!Number.isFinite(value) || value < floor) {
    throw userError(allowZero ? `${label} must be zero or more` : `${label} must be more than zero`);
  }
  return value;
};

const requireText = (value, label) => {
  if (typeof value !== 'string' || value.trim() === '') throw userError(`${label} is required`);
  return value;
};

const listOf = (rows, label) => {
  if (rows == null) return [];
  if (!Array.isArray(rows)) throw userError(`${label} must be a list`);
  return rows;
};

// Returns new rows { day, quantity, item_id } with overdue dates moved to today
const normalizeRows = (rows, { dateKey, today, label, withItem = false }) => listOf(rows, label).map((row) => ({
  day: requireDay(row?.[dateKey], `${label} date`) < today ? today : row[dateKey],
  quantity: requireAmount(row?.quantity, `${label} quantity`, { allowZero: true }),
  ...(withItem ? { item_id: requireText(row?.item_id, `${label} item`) } : {})
}));

const resultOf = (status, requested, promised, day) => ({
  status,
  requested_qty: requested,
  promised_qty: promised,
  promised_date: day,
  shortfall: requested - promised
});

// Free stock from each day onwards: the lowest projected balance from that day to the end of the horizon.
const freeFromEachDay = (onHand, inflows, outflows, today) => {
  const netByDay = new Map([[today, 0]]);
  const addNet = (day, amount) => netByDay.set(day, (netByDay.get(day) ?? 0) + amount);
  inflows.forEach((row) => addNet(row.day, row.quantity));
  outflows.forEach((row) => addNet(row.day, -row.quantity));

  let balance = onHand;
  const levels = [...netByDay.keys()].sort().map((day) => {
    balance += netByDay.get(day);
    return { day, balance };
  });

  let lowestAhead = Infinity;
  return levels.reverse().map((level) => {
    lowestAhead = Math.min(lowestAhead, level.balance);
    return { day: level.day, free: lowestAhead };
  }).reverse();
};

function promiseQuantity({ today, onHand, receipts, commitments, quantity } = {}) {
  const day = requireDay(today, 'Today');
  const stock = requireAmount(onHand, 'On hand', { allowZero: true });
  const wanted = requireAmount(quantity, 'Quantity', { allowZero: false });
  const inflows = normalizeRows(receipts, { dateKey: 'date', today: day, label: 'Receipt' });
  const outflows = normalizeRows(commitments, { dateKey: 'due_date', today: day, label: 'Commitment' });

  const levels = freeFromEachDay(stock, inflows, outflows, day);

  const full = levels.find((level) => level.free >= wanted);
  if (full) return resultOf('promised', wanted, wanted, full.day);

  const best = Math.max(...levels.map((level) => level.free));
  if (best <= 0) return resultOf('none', wanted, 0, null);

  const earliest = levels.find((level) => level.free === best);
  return resultOf('partial', wanted, best, earliest.day);
}

// Takes `quantity` from the earliest stock tranches. Returns what was taken, the tranches left, and any unmet amount.
const takeFrom = (tranches, quantity) => {
  const taken = [];
  const remainders = [];
  let needed = quantity;
  let index = 0;
  while (index < tranches.length && needed > 0) {
    const tranche = tranches[index];
    const amount = Math.min(needed, tranche.quantity);
    needed -= amount;
    if (amount > 0) taken.push({ day: tranche.day, quantity: amount });
    remainders.push({ day: tranche.day, quantity: tranche.quantity - amount });
    index += 1;
  }
  return { taken: mergeSameDay(taken), rest: [...remainders, ...tranches.slice(index)], unmet: needed };
};

// Joins neighbouring pieces that ship on the same day
const mergeSameDay = (pieces) => pieces.reduce((list, piece) => {
  const last = list[list.length - 1];
  if (last && last.day === piece.day) {
    return [...list.slice(0, -1), { day: last.day, quantity: last.quantity + piece.quantity }];
  }
  return [...list, piece];
}, []);

const sortByDay = (rows) => [...rows].sort((a, b) => (a.day < b.day ? -1 : a.day > b.day ? 1 : 0));

// Groups rows by item in one pass, keeping their order
const groupByItem = (rows) => {
  const groups = new Map();
  rows.forEach((row) => {
    if (!groups.has(row.item_id)) groups.set(row.item_id, []);
    groups.get(row.item_id).push(row);
  });
  return groups;
};

function planSplitShipments({ today, onHand, receipts, commitments, lines } = {}) {
  const day = requireDay(today, 'Today');
  const stockByItem = onHand == null ? {} : onHand;
  if (typeof stockByItem !== 'object' || Array.isArray(stockByItem)) throw userError('On hand must be a map of item to quantity');

  const inflows = normalizeRows(receipts, { dateKey: 'date', today: day, label: 'Receipt', withItem: true });
  const outflows = normalizeRows(commitments, { dateKey: 'due_date', today: day, label: 'Commitment', withItem: true });
  const orderLines = listOf(lines, 'Lines').map((line) => ({
    line_id: requireText(line?.line_id, 'Line id'),
    item_id: requireText(line?.item_id, 'Line item'),
    quantity: requireAmount(line?.quantity, 'Line quantity', { allowZero: false })
  }));

  const receiptsByItem = groupByItem(inflows);
  const commitmentsByItem = groupByItem(sortByDay(outflows));
  const itemIds = new Set([
    ...Object.keys(stockByItem), ...receiptsByItem.keys(), ...commitmentsByItem.keys(),
    ...orderLines.map((line) => line.item_id)
  ]);

  // Stock per item as dated tranches: what is on hand today, then each receipt (earliest first)
  const tranchesByItem = new Map([...itemIds].map((itemId) => [itemId, sortByDay([
    { day, quantity: requireAmount(stockByItem[itemId] ?? 0, `On hand for ${itemId}`, { allowZero: true }) },
    ...(receiptsByItem.get(itemId) ?? []).map((row) => ({ day: row.day, quantity: row.quantity }))
  ])]));

  // Committed orders take stock first, earliest due date first. Their unmet part is not shipped, so it is dropped here.
  for (const [itemId, dueOrders] of commitmentsByItem) {
    const remaining = dueOrders.reduce(
      (tranches, order) => takeFrom(tranches, order.quantity).rest,
      tranchesByItem.get(itemId)
    );
    tranchesByItem.set(itemId, remaining);
  }

  // Each line, in the order given, takes the earliest stock left for its item
  const parts = [];
  const unfilled = [];
  for (const line of orderLines) {
    const { taken, rest, unmet } = takeFrom(tranchesByItem.get(line.item_id) ?? [], line.quantity);
    tranchesByItem.set(line.item_id, rest);
    taken.forEach((piece) => parts.push({
      line_id: line.line_id, item_id: line.item_id, quantity: piece.quantity, ship_date: piece.day
    }));
    if (unmet > 0) unfilled.push({ line_id: line.line_id, item_id: line.item_id, quantity: unmet });
  }

  return { parts, unfilled };
}

module.exports = { promiseQuantity, planSplitShipments };
