// Returns rules on top of the live RMA tables (inventory.rmas / rma_lines): inspection disposition suggestion,
// restocking fee, refund proposal and return-reason analytics.
// Dispositions use the live vocabulary that inventory.rma_dispose accepts, so a suggestion can be applied as is.
// Pure functions, no database and no AI. Bad input throws TypeError (shown to the caller as a 400).
// Money is worked in whole cents so totals never drift.

const CONDITIONS = ['new', 'opened', 'damaged', 'defective', 'missing_parts'];
// Same values and order as the live check rma_lines_disposition_check / inventory.rma_dispose
const DISPOSITIONS = ['restock', 'scrap', 'refurbish', 'return_to_vendor'];
const REASONS = ['defective', 'wrong_item', 'damaged_in_transit', 'not_as_described', 'changed_mind', 'no_longer_needed', 'other'];
// Reasons (or the defective grade) where the fault is ours or the maker's: no restocking fee.
const FEE_WAIVED_REASONS = ['defective', 'wrong_item'];

const DEFAULT_DISPOSITION = {
  new: 'restock',
  opened: 'restock',
  damaged: 'refurbish',
  defective: 'return_to_vendor',
  missing_parts: 'refurbish'
};
const DEFAULT_FEE_PCT = { new: 0, opened: 15, damaged: 25, defective: 0, missing_parts: 15 };
const DEFAULT_WINDOW_DAYS = 30;
const DEFAULT_PRIORITY = 100;
const MAX_DAYS = 36500;
const MAX_QTY = 9999999; // live rma_create/rma_receive accept up to 7 digits
const MAX_MONEY = 1e12;
const DAY_MS = 86400000;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

const bad = (message) => new TypeError(message);

// ---------------------------------------------------------------- small helpers

const toCents = (value) => Math.round(Number((Number(value) * 100).toFixed(6)));
const fromCents = (cents) => cents / 100;

const money = (value, label) => {
  const n = Number(value ?? 0);
  if (!Number.isFinite(n) || n < 0 || n > MAX_MONEY) throw bad(`${label} must be an amount of 0 or more`);
  return n;
};

const wholeDays = (value, label, fallback) => {
  if (value == null || value === '') return fallback;
  const n = Number(value);
  if (!Number.isInteger(n) || n < 0 || n > MAX_DAYS) throw bad(`${label} must be a whole number of days`);
  return n;
};

const parseDate = (value, label) => {
  if (typeof value !== 'string' || !DATE.test(value)) throw bad(`${label} must be a date like 2026-12-31`);
  const ms = Date.parse(`${value}T00:00:00Z`);
  if (Number.isNaN(ms) || new Date(ms).toISOString().slice(0, 10) !== value) throw bad(`${label} is not a real date`);
  return ms;
};

const daysBetween = (from, to) => Math.max(0, Math.round((parseDate(to, 'Date') - parseDate(from, 'Date')) / DAY_MS));

const checkCondition = (condition) => {
  if (!CONDITIONS.includes(condition)) throw bad(`Condition must be one of: ${CONDITIONS.join(', ')}`);
  return condition;
};

const checkReason = (reason) => {
  if (!REASONS.includes(reason)) throw bad(`Reason must be one of: ${REASONS.join(', ')}`);
  return reason;
};

// ---------------------------------------------------------------- rule matching

const inBand = (rule, days) => days >= (rule.min_days ?? 0) && (rule.max_days == null || days <= rule.max_days);

// Most specific rule first: category rule, then exact condition, then narrower day band, then priority, then id.
const specificity = (rule) => [
  rule.category_id ? 0 : 1,
  rule.condition ? 0 : 1,
  rule.max_days == null ? MAX_DAYS + 1 : rule.max_days - (rule.min_days ?? 0),
  rule.priority ?? DEFAULT_PRIORITY,
  String(rule.id ?? '')
];

const compareRules = (a, b) => {
  const ka = specificity(a);
  const kb = specificity(b);
  for (let i = 0; i < ka.length; i += 1) {
    if (ka[i] < kb[i]) return -1;
    if (ka[i] > kb[i]) return 1;
  }
  return 0;
};

const bestRule = (rules, { condition, days, category_id: categoryId }) => (rules || [])
  .filter((rule) => (rule.condition == null || rule.condition === condition)
    && (rule.category_id == null || rule.category_id === categoryId)
    && inBand(rule, days))
  .sort(compareRules)[0] || null;

const ruleBand = (body) => {
  const minDays = wholeDays(body.min_days, 'From day', 0);
  const maxDays = wholeDays(body.max_days, 'To day', null);
  if (maxDays != null && maxDays < minDays) throw bad('To day must be on or after from day');
  const priority = body.priority == null || body.priority === '' ? DEFAULT_PRIORITY : Number(body.priority);
  if (!Number.isInteger(priority) || priority < 0 || priority > 10000) throw bad('Priority must be a whole number from 0 to 10000');
  return { min_days: minDays, max_days: maxDays, priority };
};

const normaliseDispositionRule = (body = {}) => {
  const condition = checkCondition(body.condition);
  if (!DISPOSITIONS.includes(body.disposition)) throw bad(`Disposition must be one of: ${DISPOSITIONS.join(', ')}`);
  const { min_days: minDays, max_days: maxDays, priority } = ruleBand(body);
  return { condition, category_id: body.category_id || null, min_days: minDays, max_days: maxDays, disposition: body.disposition, priority };
};

const normaliseFeeRule = (body = {}) => {
  const condition = body.condition == null || body.condition === '' ? null : checkCondition(body.condition);
  const pct = Number(body.fee_pct);
  if (body.fee_pct == null || body.fee_pct === '' || !Number.isFinite(pct) || pct < 0 || pct > 100) {
    throw bad('Fee must be a percentage from 0 to 100');
  }
  const { min_days: minDays, max_days: maxDays, priority } = ruleBand(body);
  return { condition, category_id: body.category_id || null, min_days: minDays, max_days: maxDays, fee_pct: pct, priority };
};

// ---------------------------------------------------------------- disposition and fee

const chooseDisposition = ({ condition, days, category_id: categoryId = null }, rules) => {
  checkCondition(condition);
  const rule = bestRule((rules || []).filter((r) => r.condition), { condition, days, category_id: categoryId });
  if (rule) return { disposition: rule.disposition, rule_id: rule.id ?? null };
  return { disposition: DEFAULT_DISPOSITION[condition], rule_id: null };
};

const restockingFeePct = ({ condition, days, reason, category_id: categoryId = null }, rules) => {
  checkCondition(condition);
  if (condition === 'defective' || FEE_WAIVED_REASONS.includes(reason)) return { fee_pct: 0, waived: true, rule_id: null };
  const rule = bestRule(rules, { condition, days, category_id: categoryId });
  if (rule) return { fee_pct: Number(rule.fee_pct), waived: false, rule_id: rule.id ?? null };
  return { fee_pct: DEFAULT_FEE_PCT[condition], waived: false, rule_id: null };
};

// ---------------------------------------------------------------- quantities

// What can be refunded is what physically came back (rma_lines.received, set by inventory.rma_receive)
const receivedQty = (line) => {
  const n = Number(line.received);
  if (!Number.isInteger(n) || n < 0 || n > MAX_QTY) throw bad('Received quantity must be a whole number of 0 or more');
  return n;
};

// ---------------------------------------------------------------- refund

// One line's refund. Nothing is paid here: the result is a proposal a person approves.
const refundLine = (line, { windowDays, feeRules, receivedOn }) => {
  if (!line.condition) throw bad('Inspect every received line before proposing a refund');
  const qty = receivedQty(line);
  const days = daysBetween(line.sold_on, receivedOn);
  const outsideWindow = days > windowDays;
  const fee = restockingFeePct({ condition: line.condition, days, reason: line.reason, category_id: line.category_id }, feeRules);

  const grossC = toCents(money(line.unit_price, 'Unit price')) * qty;
  const feeC = Math.round((grossC * fee.fee_pct) / 100);
  const deductionC = toCents(money(line.missing_parts_deduction, 'Missing parts deduction'));
  // Amount paid defaults to the price of what came back when the sale record is not known
  const paidC = line.amount_paid == null || line.amount_paid === '' ? grossC : toCents(money(line.amount_paid, 'Amount paid'));
  const paidLeftC = Math.max(0, paidC - toCents(money(line.already_refunded, 'Already refunded')));

  const beforeCapC = Math.max(0, grossC - feeC - deductionC);
  const refundC = outsideWindow ? 0 : Math.min(beforeCapC, paidLeftC);
  return {
    line_id: line.id ?? null,
    item_id: line.item_id ?? null,
    condition: line.condition,
    reason: line.reason ?? null,
    qty_received: qty,
    days_since_sale: days,
    outside_window: outsideWindow,
    gross: fromCents(grossC),
    fee_pct: fee.fee_pct,
    fee_waived: fee.waived,
    fee_rule_id: fee.rule_id,
    restocking_fee: fromCents(feeC),
    missing_parts_deduction: fromCents(deductionC),
    paid_remaining: fromCents(paidLeftC),
    capped: !outsideWindow && beforeCapC > paidLeftC,
    refund: fromCents(refundC)
  };
};

const proposeRefund = ({ lines, settings = {}, feeRules = [], receivedOn }) => {
  if (!Array.isArray(lines) || lines.length === 0) throw bad('A return needs at least one line');
  parseDate(receivedOn, 'Received date');
  const windowDays = wholeDays(settings.return_window_days, 'Return window', DEFAULT_WINDOW_DAYS);
  // Lines where nothing came back have nothing to refund
  const counted = lines.filter((line) => receivedQty(line) > 0);
  if (counted.length === 0) throw bad('Nothing was received on this return');
  const out = counted.map((line) => refundLine(line, { windowDays, feeRules, receivedOn }));
  const name = (l, i) => (l.line_id ? `Line ${l.line_id}` : `Line ${i + 1}`);
  const warnings = [
    ...out.map((l, i) => (l.outside_window
      ? `${name(l, i)} came back ${l.days_since_sale} days after sale, past the ${windowDays}-day window: no refund proposed`
      : null)),
    ...out.map((l, i) => (l.capped ? `${name(l, i)} is capped at what is left of the amount paid` : null))
  ].filter(Boolean);
  const sum = (key) => fromCents(out.reduce((acc, l) => acc + toCents(l[key]), 0));
  return {
    return_window_days: windowDays,
    received_on: receivedOn,
    lines: out,
    total_gross: sum('gross'),
    total_fees: sum('restocking_fee'),
    total_deductions: sum('missing_parts_deduction'),
    total_paid: sum('paid_remaining'),
    total_refund: sum('refund'),
    warnings
  };
};

// ---------------------------------------------------------------- analytics

const groupBy = (rows, keyOf) => {
  const map = new Map();
  rows.forEach((row) => {
    const key = keyOf(row);
    const entry = map.get(key) || { key, lines: 0, qty: 0, cents: 0 };
    entry.lines += 1;
    entry.qty += Number(row.qty) || 0;
    entry.cents += toCents(row.value || 0);
    map.set(key, entry);
  });
  return [...map.values()]
    .map(({ cents, ...rest }) => ({ ...rest, value: fromCents(cents) }))
    .sort((a, b) => b.value - a.value || b.qty - a.qty || String(a.key).localeCompare(String(b.key)));
};

const returnAnalytics = ({ returned = [], sold = [], top = 10 }) => {
  if (!Array.isArray(returned) || !Array.isArray(sold)) throw bad('Returned and sold must be lists');
  const limit = Number.isInteger(top) && top > 0 ? Math.min(top, 500) : 10;

  const soldByItem = new Map();
  sold.forEach((row) => soldByItem.set(row.item_id, (soldByItem.get(row.item_id) || 0) + (Number(row.qty) || 0)));

  const byItem = groupBy(returned, (r) => r.item_id ?? null);
  const rates = byItem
    .filter((r) => r.key != null)
    .map((r) => {
      const soldQty = soldByItem.get(r.key) || 0;
      return {
        item_id: r.key,
        returned_qty: r.qty,
        sold_qty: soldQty,
        return_rate: soldQty > 0 ? Math.round((r.qty / soldQty) * 10000) / 10000 : null,
        no_sales: soldQty <= 0
      };
    })
    .sort((a, b) => {
      if (a.return_rate == null && b.return_rate == null) return b.returned_qty - a.returned_qty || a.item_id.localeCompare(b.item_id);
      if (a.return_rate == null) return 1;
      if (b.return_rate == null) return -1;
      return b.return_rate - a.return_rate || b.returned_qty - a.returned_qty || a.item_id.localeCompare(b.item_id);
    })
    .slice(0, limit);

  const byPeriod = groupBy(returned, (r) => String(r.date || '').slice(0, 7) || null)
    .sort((a, b) => String(a.key).localeCompare(String(b.key)));

  return {
    totals: {
      lines: returned.length,
      qty: returned.reduce((acc, r) => acc + (Number(r.qty) || 0), 0),
      value: fromCents(returned.reduce((acc, r) => acc + toCents(r.value || 0), 0))
    },
    by_reason: groupBy(returned, (r) => r.reason ?? null),
    by_item: byItem,
    by_supplier: groupBy(returned, (r) => r.supplier_id ?? null),
    by_period: byPeriod,
    top_return_rate: rates
  };
};

module.exports = {
  CONDITIONS,
  DISPOSITIONS,
  REASONS,
  DEFAULT_WINDOW_DAYS,
  daysBetween,
  checkCondition,
  checkReason,
  receivedQty,
  chooseDisposition,
  restockingFeePct,
  normaliseDispositionRule,
  normaliseFeeRule,
  proposeRefund,
  returnAnalytics,
  parseDate
};
