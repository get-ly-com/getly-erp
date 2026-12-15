// Collections dunning ladder: pure rule functions, no database and no AI.
// A ladder is an ordered list of steps per tenant (accounting.dunning_steps), each firing at a
// configured number of days overdue (reminder, call, hold the account, or send to an agency).
// This module only picks the right step for a given days-overdue figure, renders the step's
// letter/email text with the invoice's own details, and buckets a collections queue by age.

const MAX_TEMPLATE = 4000;
const MAX_TITLE = 200;

// A dunning step's own action, in the vocabulary collection_action_log already uses
const LOG_ACTION = { reminder: 'reminder', call: 'call', hold: 'stop_supply', agency: 'escalate' };
const STEP_ACTIONS = Object.keys(LOG_ACTION);

// Standard AR aging buckets for the collectors' work queue
const AGING_BUCKETS = [
  { label: 'current', max: 0 },
  { label: '1-30', max: 30 },
  { label: '31-60', max: 60 },
  { label: '61-90', max: 90 },
  { label: '90+', max: Infinity },
];

const bucketLabel = (daysOverdue) => {
  const days = Number(daysOverdue) || 0;
  if (days <= 0) return 'current';
  return AGING_BUCKETS.find((bucket) => days <= bucket.max).label;
};

/**
 * Pick the furthest-along active step whose trigger day has been reached.
 * steps: [{ id, daysOverdue, stepOrder, action, title, letterTemplate, active }]
 * Returns null when no step's trigger day has been reached yet (or there are no active steps).
 */
const stepForDays = (steps, daysOverdue) => {
  const days = Number(daysOverdue) || 0;
  const due = (steps || []).filter((step) => step.active !== false && step.daysOverdue <= days);
  if (!due.length) return null;
  return due.reduce((furthest, step) => (step.daysOverdue > furthest.daysOverdue ? step : furthest));
};

const logActionFor = (step) => LOG_ACTION[step.action] || 'other';

const PLACEHOLDERS = {
  customerName: (vars) => vars.customerName || 'Customer',
  invoiceNumber: (vars) => vars.invoiceNumber || '',
  dueDate: (vars) => vars.dueDate || '',
  daysOverdue: (vars) => String(Math.max(0, Math.round(Number(vars.daysOverdue) || 0))),
  balance: (vars) => (Math.round((Number(vars.balance) || 0) * 100) / 100).toFixed(2),
};

/**
 * Fill {{placeholder}} tokens in a letter template with the invoice's own details.
 * Unknown tokens are left as-is so a typo in a template is visible, not silently dropped.
 */
const renderTemplate = (template, vars = {}) => {
  if (!template) return '';
  return String(template).slice(0, MAX_TEMPLATE).replace(/\{\{\s*(\w+)\s*\}\}/g, (full, key) => {
    const resolve = PLACEHOLDERS[key];
    return resolve ? resolve(vars) : full;
  });
};

/**
 * Group a collections-queue's items (from ar-credit-calc's buildCollectionsQueue) into AR aging
 * buckets, each with its own totals, sorted by balance within the bucket (worst first).
 */
const bucketQueue = (items = []) => {
  const byLabel = new Map(AGING_BUCKETS.map((bucket) => [bucket.label, []]));
  items.forEach((item) => {
    const label = bucketLabel(item.daysOverdue);
    byLabel.get(label).push(item);
  });
  const round2 = (value) => Math.round(value * 100) / 100;
  const buckets = AGING_BUCKETS.map((bucket) => {
    const bucketItems = byLabel.get(bucket.label).sort((a, b) => b.valueAtRisk - a.valueAtRisk || b.balance - a.balance);
    return {
      label: bucket.label,
      count: bucketItems.length,
      balance: round2(bucketItems.reduce((sum, item) => sum + item.balance, 0)),
      valueAtRisk: round2(bucketItems.reduce((sum, item) => sum + item.valueAtRisk, 0)),
      items: bucketItems,
    };
  });
  return {
    buckets,
    totals: {
      count: items.length,
      balance: round2(items.reduce((sum, item) => sum + item.balance, 0)),
      valueAtRisk: round2(items.reduce((sum, item) => sum + item.valueAtRisk, 0)),
    },
  };
};

module.exports = { STEP_ACTIONS, MAX_TITLE, MAX_TEMPLATE, bucketLabel, stepForDays, logActionFor, renderTemplate, bucketQueue, AGING_BUCKETS };
