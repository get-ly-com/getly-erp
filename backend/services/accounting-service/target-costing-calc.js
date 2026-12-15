// Target costing maths. Pure functions, no database and no I/O.
//
// Target costing works backwards from the market: given the price the market will bear and the
// margin the business needs, it finds the most the product can cost to make ("target cost").
// That target cost is then compared with what the product actually costs today (its stock cost,
// or a bill-of-materials rollup for a made item) to show the gap still to close.

const invalid = (message) => Object.assign(new Error(message), { status: 400 });

const round = (value, places) => {
  const factor = 10 ** places;
  return Math.round((value + Number.EPSILON) * factor) / factor;
};

const requireAmount = (value, label, { allowZero = false } = {}) => {
  const number = Number(value);
  if (!Number.isFinite(number)) throw invalid(`${label} must be a number`);
  if (allowZero ? number < 0 : number <= 0) {
    throw invalid(allowZero ? `${label} must be zero or more` : `${label} must be more than zero`);
  }
  return number;
};

// Margin is a percentage of the selling price, 0 to 100 inclusive.
// 0% means the target cost equals the price (no margin asked for).
// 100% means the target cost is zero (the entire price is margin) - an edge case, not an error.
const requireMarginPct = (value) => {
  const number = Number(value);
  if (!Number.isFinite(number)) throw invalid('Target margin % must be a number');
  if (number < 0 || number > 100) throw invalid('Target margin % must be between 0 and 100');
  return number;
};

// Backs into the maximum allowable cost from a target price and a target margin on that price.
// cost = price * (1 - margin/100)
function backIntoTargetCost({ targetPrice, targetMarginPct } = {}) {
  const price = requireAmount(targetPrice, 'Target price');
  const marginPct = requireMarginPct(targetMarginPct);
  const targetCost = round(price * (1 - marginPct / 100), 4);
  return { targetPrice: price, targetMarginPct: marginPct, targetCost };
}

// Compares the target cost against what the item actually costs today and reports the gap to close.
// A positive gap means the actual cost is above the target (cost must come down to hit the margin).
// A negative gap means the actual cost is already under the target (margin is being beaten).
function costGap({ targetCost, actualCost } = {}) {
  const target = requireAmount(targetCost, 'Target cost', { allowZero: true });
  const actual = requireAmount(actualCost, 'Actual cost', { allowZero: true });
  const gap = round(actual - target, 4);
  const gapPct = target > 0 ? round((gap / target) * 100, 2) : null;
  const status = gap > 0 ? 'over_target' : gap < 0 ? 'under_target' : 'on_target';
  return { targetCost: target, actualCost: actual, gap, gapPct, status };
}

// Runs both steps together: price + margin -> target cost -> gap against the actual cost.
function evaluateTargetCost({ targetPrice, targetMarginPct, actualCost } = {}) {
  const target = backIntoTargetCost({ targetPrice, targetMarginPct });
  const gap = costGap({ targetCost: target.targetCost, actualCost });
  return { ...target, ...gap };
}

module.exports = { backIntoTargetCost, costGap, evaluateTargetCost };
