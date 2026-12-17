// Cross-docking plan: match inbound receipt lines to open outbound lines for the same SKU.
// Receipts go straight to dispatch while outbound need is open; the rest is reported for putaway.
// Pure function: never mutates its inputs and never touches the database.

const isPositiveNumber = (value) => typeof value === 'number' && Number.isFinite(value) && value > 0;

const requireLine = (line, label) => {
  if (!line || typeof line !== 'object') throw new TypeError(`${label} line must be an object`);
  if (typeof line.id !== 'string' || line.id.length === 0) throw new TypeError(`${label} line needs an id`);
  if (typeof line.sku !== 'string' || line.sku.length === 0) throw new TypeError(`${label} line ${line.id} needs a sku`);
  if (!isPositiveNumber(line.qty)) throw new TypeError(`${label} line ${line.id} needs a positive qty`);
};

// Lines with no due date sort after every dated line
const dueTime = (line) => {
  if (!line.due) return Number.POSITIVE_INFINITY;
  const time = Date.parse(line.due);
  return Number.isNaN(time) ? Number.POSITIVE_INFINITY : time;
};

// Open outbound need for one SKU, earliest due first, then input order
const openNeedsFor = (sku, needs) => needs
  .map((need, position) => ({ need, position }))
  .filter(({ need }) => need.line.sku === sku && need.remaining > 0)
  .sort((a, b) => dueTime(a.need.line) - dueTime(b.need.line) || a.position - b.position)
  .map(({ need }) => need);

const planCrossDock = (inbound, outbound) => {
  inbound.forEach((line) => requireLine(line, 'Inbound'));
  outbound.forEach((line) => requireLine(line, 'Outbound'));

  // Remaining open need per outbound line (the input lines are never changed)
  const needs = outbound.map((line) => ({ line, remaining: line.qty }));
  const dispatch = [];
  const putaway = [];

  inbound.forEach((receipt) => {
    let left = receipt.qty;

    openNeedsFor(receipt.sku, needs).forEach((need) => {
      if (left <= 0) return;
      const take = Math.min(left, need.remaining);
      need.remaining -= take;
      left -= take;
      dispatch.push({ inbound_id: receipt.id, outbound_id: need.line.id, sku: receipt.sku, qty: take });
    });

    if (left > 0) putaway.push({ inbound_id: receipt.id, sku: receipt.sku, qty: left });
  });

  const unmet = needs
    .filter(({ remaining }) => remaining > 0)
    .map(({ line, remaining }) => ({ outbound_id: line.id, sku: line.sku, qty: remaining }));

  return { dispatch, putaway, unmet };
};

module.exports = { planCrossDock };
