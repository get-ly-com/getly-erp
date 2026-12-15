// Activity-based costing: spread each activity's cost pool across cost objects (products, jobs, customers)
// in proportion to the driver units each one used. Pure functions only; the database layer lives in abc-costing.js.

const CENTS = 100;
const round2 = (value) => Math.round(value * CENTS) / CENTS;
const isAmount = (value) => Number.isFinite(value) && value >= 0;

function validateActivity(activity) {
  const errors = [];
  if (!isAmount(activity.poolAmount)) {
    errors.push(`${activity.name}: pool must be a number of zero or more`);
  }
  for (const driver of activity.drivers) {
    if (!isAmount(driver.units)) {
      errors.push(`${activity.name}: units must be a number of zero or more (${driver.costObject})`);
    }
  }
  return errors;
}

// Gives any rounding difference to the largest allocation so the rows add back to the pool exactly.
function withRoundingResidual(allocations, pool) {
  if (allocations.length === 0) return allocations;
  const allocated = round2(allocations.reduce((sum, row) => sum + row.amount, 0));
  const residual = round2(pool - allocated);
  if (residual === 0) return allocations;
  const largest = allocations.reduce((best, row) => (row.units > best.units ? row : best));
  return allocations.map((row) => (row === largest ? { ...row, amount: round2(row.amount + residual) } : row));
}

function allocateActivity(activity) {
  const totalUnits = activity.drivers.reduce((sum, driver) => sum + driver.units, 0);
  if (totalUnits === 0) {
    const error = activity.poolAmount > 0 ? `${activity.name}: no driver volume, so the pool cannot be allocated` : null;
    return { row: { id: activity.id, name: activity.name, poolAmount: activity.poolAmount, totalUnits, rate: 0, allocations: [], allocatedTotal: 0, unallocated: round2(activity.poolAmount) }, error };
  }
  const rate = activity.poolAmount / totalUnits;
  const rawAllocations = activity.drivers.map((driver) => ({
    costObject: driver.costObject,
    units: driver.units,
    amount: round2(driver.units * rate),
  }));
  const allocations = withRoundingResidual(rawAllocations, round2(activity.poolAmount));
  const allocatedTotal = round2(allocations.reduce((sum, row) => sum + row.amount, 0));
  return {
    row: {
      id: activity.id,
      name: activity.name,
      poolAmount: activity.poolAmount,
      totalUnits,
      rate: round2(rate),
      allocations,
      allocatedTotal,
      unallocated: round2(activity.poolAmount - allocatedTotal),
    },
    error: null,
  };
}

function sumByCostObject(activityRows) {
  const totals = new Map();
  for (const row of activityRows) {
    for (const allocation of row.allocations) {
      totals.set(allocation.costObject, round2((totals.get(allocation.costObject) || 0) + allocation.amount));
    }
  }
  return [...totals.entries()].map(([costObject, total]) => ({ costObject, total }));
}

function computeAbc(activities) {
  const errors = activities.flatMap(validateActivity);
  const rows = [];
  for (const activity of activities) {
    if (errors.some((message) => message.startsWith(`${activity.name}:`))) continue;
    const { row, error } = allocateActivity(activity);
    rows.push(row);
    if (error) errors.push(error);
  }
  return { activities: rows, objects: sumByCostObject(rows), errors };
}

module.exports = { computeAbc, round2 };
