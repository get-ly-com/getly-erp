// Wage garnishments: pure helpers for the garnishments routes, plus computeDeductions, a JS mirror
// of the live hr.wg8080_compute() database function (see supabase/migrations/6360_wage_garnishments.sql).
// Pure functions, no I/O, no AI.
//
// The database function is the one actually used when a pay run is previewed or recorded — this
// module's computeDeductions exists so the priority ordering / cap / partial-satisfaction logic can
// be covered by node --test without a database. Keep the two in lockstep: any change to the math in
// the migration's hr.wg8080_compute must be mirrored here, and vice versa.

const KINDS = ['court_order', 'child_support', 'tax_levy', 'student_loan', 'other'];
const METHODS = ['fixed', 'percent'];
const STATUSES = ['active', 'paused', 'done', 'cancelled'];
const MAX_AMOUNT = 1e10;
const MAX_TOTAL_OWED = 1e12;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const payee = (value) => {
  const text = typeof value === 'string' ? value.trim() : '';
  if (!text || text.length > 200) throw badRequest('Enter who the order is paid to, up to 200 characters');
  return text;
};

const kind = (value) => {
  if (value === undefined || value === null || value === '') return 'court_order';
  if (!KINDS.includes(value)) throw badRequest(`Pick a type of order: ${KINDS.join(', ')}`);
  return value;
};

const method = (value) => {
  if (value === undefined || value === null || value === '') return 'fixed';
  if (!METHODS.includes(value)) throw badRequest('Pick fixed or percent');
  return value;
};

// amount is required and must be > 0 when method is fixed; percent is required and must be > 0 when
// method is percent. The other of the pair defaults to 0, matching wage_garnishments_check1.
const amountAndPercent = (resolvedMethod, body) => {
  const amount = body.amount === undefined || body.amount === null || body.amount === '' ? 0 : Number(body.amount);
  const percent = body.percent === undefined || body.percent === null || body.percent === '' ? 0 : Number(body.percent);
  if (!Number.isFinite(amount) || amount < 0 || amount >= MAX_AMOUNT) throw badRequest('Enter a valid amount');
  if (!Number.isFinite(percent) || percent < 0 || percent > 100) throw badRequest('Enter a percent between 0 and 100');
  if (resolvedMethod === 'fixed' && !(amount > 0)) throw badRequest('Enter the fixed amount to deduct each pay period');
  if (resolvedMethod === 'percent' && !(percent > 0)) throw badRequest('Enter the percent of take-home pay to deduct');
  return { amount, percent };
};

const protectedNet = (value) => {
  if (value === undefined || value === null || value === '') return 0;
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed < 0 || parsed >= MAX_AMOUNT) throw badRequest('Enter a valid protected net amount');
  return parsed;
};

const totalOwed = (value) => {
  if (value === undefined || value === null || value === '') return null;
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || !(parsed > 0) || parsed >= MAX_TOTAL_OWED) throw badRequest('Enter the total amount owed, or leave it blank for no limit');
  return parsed;
};

const priority = (value) => {
  if (value === undefined || value === null || value === '') return 1;
  const parsed = Number(value);
  if (!Number.isInteger(parsed) || parsed < 1 || parsed > 99) throw badRequest('Priority must be a whole number from 1 (processed first) to 99');
  return parsed;
};

const DATE = /^\d{4}-\d{2}-\d{2}$/;

const date = (value, message) => {
  if (typeof value !== 'string' || !DATE.test(value) || Number.isNaN(Date.parse(value))) throw badRequest(message);
  return value;
};

const optionalDate = (value, message) => (value === undefined || value === null || value === '' ? null : date(value, message));

const optionalText = (value, max) => {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string') throw badRequest('That value must be text');
  const text = value.trim().slice(0, max);
  return text || null;
};

const status = (value) => {
  if (!STATUSES.includes(value)) throw badRequest(`Unknown status: pick one of ${STATUSES.join(', ')}`);
  return value;
};

// Assembles and validates a full garnishment order from a request body, for both create and update.
const garnishmentFields = (body) => {
  const resolvedMethod = method(body.method);
  const { amount, percent } = amountAndPercent(resolvedMethod, body);
  const startDate = body.start_date === undefined || body.start_date === null || body.start_date === ''
    ? null
    : date(body.start_date, 'Enter a valid start date');
  const endDate = optionalDate(body.end_date, 'Enter a valid end date');
  if (startDate && endDate && endDate < startDate) throw badRequest('End date cannot be before the start date');
  return {
    kind: kind(body.kind),
    reference: optionalText(body.reference, 100),
    payee: payee(body.payee),
    method: resolvedMethod,
    amount,
    percent,
    protected_net: protectedNet(body.protected_net),
    total_owed: totalOwed(body.total_owed),
    priority: priority(body.priority),
    start_date: startDate,
    end_date: endDate,
    notes: optionalText(body.notes, 2000)
  };
};

// A JS mirror of hr.wg8080_compute(): given one employee's take-home pay for the period and their
// active orders (already filtered to this period and sorted by priority then created_at, as the SQL
// does), returns the amount to deduct for each order plus a human reason, in the same priority order.
//
// order shape: { id, method: 'fixed'|'percent', amount, percent, protectedNet, totalOwed, held }
//   held = the amount already recorded toward this order in OTHER pay runs (not this one).
const round2 = (value) => Math.round((value + Number.EPSILON) * 100) / 100;

const computeDeductions = (takeHomePay, orders) => {
  let left = Number(takeHomePay) || 0;
  const results = [];
  for (const order of orders) {
    let want;
    let why;
    if (order.method === 'fixed') {
      want = order.amount;
      why = `Fixed order of ${order.amount.toFixed(2)}.`;
    } else {
      want = round2(left * order.percent / 100);
      why = `${order.percent}% of take-home ${left.toFixed(2)}.`;
    }
    let take = want;
    if (order.totalOwed != null) {
      const balance = Math.max(order.totalOwed - (order.held || 0), 0);
      if (take > balance) {
        take = balance;
        why += ` Capped at the ${balance.toFixed(2)} still owed.`;
      }
    }
    const protectedAmount = order.protectedNet || 0;
    const room = Math.max(left - protectedAmount, 0);
    if (take > room) {
      take = room;
      why += ` Cut so the person keeps the protected ${protectedAmount.toFixed(2)}.`;
    }
    take = round2(Math.max(take, 0));
    const held = (order.held || 0) + take;
    const fullySatisfied = order.totalOwed != null && held >= order.totalOwed;
    results.push({ id: order.id, amount: take, why, held, fully_satisfied: fullySatisfied });
    left -= take;
  }
  return results;
};

module.exports = {
  KINDS,
  METHODS,
  STATUSES,
  badRequest,
  payee,
  kind,
  method,
  protectedNet,
  totalOwed,
  priority,
  date,
  optionalDate,
  optionalText,
  status,
  garnishmentFields,
  computeDeductions,
  round2
};
